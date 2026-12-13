//============================================================================
//
//  Bally Midway MCR I / II / III arcade hardware for MiSTer
//  Copyright (C) 2026 Rodimus
//
//  Top level carried over from the Rodimus Gottlieb / Williams / Exidy cores (Pac-Man core lineage, MikeJ / Sorgelig)
//
//  Permission is hereby granted, free of charge, to any person obtaining a
//  copy of this software and associated documentation files (the "Software"),
//  to deal in the Software without restriction, including without limitation
//  the rights to use, copy, modify, merge, publish, distribute, sublicense,
//  and/or sell copies of the Software, and to permit persons to whom the
//  Software is furnished to do so, subject to the following conditions:
//
//  The above copyright notice and this permission notice shall be included in
//  all copies or substantial portions of the Software.
//
//  THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
//  IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
//  FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
//  AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
//  LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING
//  FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER
//  DEALINGS IN THE SOFTWARE.
//
//============================================================================

module emu
(
    `include "sys/emu_ports.vh"
);

wire        CLK_SYS;
wire        locked;
wire [127:0] status;
wire  [1:0] buttons;
wire        forced_scandoubler;
wire [10:0] ps2_key;
wire        ioctl_download;
wire        ioctl_upload;
wire        ioctl_upload_req;
wire  [7:0] ioctl_din;
wire        ioctl_wr;
wire  [7:0] ioctl_index;
wire [26:0] ioctl_addr27;                     // hps_io's full address: the artwork download can pass 32 MB
wire [24:0] ioctl_addr = ioctl_addr27[24:0];  // every other ioctl user
wire  [7:0] ioctl_dout;
wire [31:0] joystick_0;                       // [25:16] = player 1's operator slots (Service Mode ... Door 2 Lock)
wire [15:0] joystick_1, joystick_2, joystick_3;
wire [21:0] gamma_bus;
wire        direct_video;
wire        video_rotated;
wire        pause_cpu;
wire        hblank, vblank;
wire        video_field;

assign ADC_BUS  = 'Z;
assign USER_OUT = '1;
assign {UART_RTS, UART_TXD, UART_DTR} = 0;
assign {SD_SCK, SD_MOSI, SD_CS} = 'Z;
assign {SDRAM_DQ, SDRAM_A, SDRAM_BA, SDRAM_CLK, SDRAM_CKE, SDRAM_DQML, SDRAM_DQMH, SDRAM_nWE, SDRAM_nCAS, SDRAM_nRAS, SDRAM_nCS} = 'Z;

assign VGA_F1 = video_field;   // native 480i: the field tells the scaler / analog path which lines this is
assign VGA_SCALER = 0;
assign VGA_DISABLE = 0;
assign FB_FORCE_BLANK = 0;
assign HDMI_FREEZE = 0;
assign HDMI_BLACKOUT = 0;
assign HDMI_BOB_DEINT = 0;

wire [15:0] audio_l, audio_r;
assign AUDIO_L = pause_cpu ? 16'd0 : audio_l;
assign AUDIO_R = pause_cpu ? 16'd0 : audio_r;
assign AUDIO_S = 1;   // signed
assign AUDIO_MIX = 0;

assign LED_DISK  = 0;
assign LED_POWER = 0;
assign LED_USER  = ioctl_download;
assign BUTTONS = 0;

///////////////////////////////////////////////////

// MRA index 1 (layout in tools/mra_cfg.py; first 148 bytes as the Gottlieb / Exidy cores):
//   byte 0      game id (informational)
//   byte 1      flags: [0] 4-way joystick, [1] mirror X, [2] mirror Y, [4] vertical, [7] vertical is ROT90 (cw)
//   bytes 4-11  idle level of the 8 ports (IP0, IP1, IP2, IP3, IP4, SSIO DIP, P24, P2C)
//   bytes 12-19 per port: DIP switch byte that supplies it (bit 7 set = none, use the idle byte)
//   bytes 20-83 input map, one byte per port bit (bit 0 first): control id, 0 = none; a pressed control inverts its bit
//   bytes 84-147 per port bit: which bit of its DIP switch byte supplies it
//   bytes 148-163 board config: CPU board, sprite board, sound, game I/O, sprite offsets, analog x3, stick range,
//               analog sensitivity x3, key delta x3
reg [7:0] game_var    = 8'd0;
reg [7:0] game_flags  = 8'h00;
reg [7:0] cfg[16]     = '{8'd1,8'd0,8'd0,8'd0,8'd0,8'd0,8'd0,8'd0,8'd0,8'd0,8'd0,8'd0,8'd0,8'd0,8'd0,8'd0};
reg [5:0] in_map[64];
reg [7:0] port_idle[8] = '{8'hFF,8'hFF,8'hFF,8'hFF,8'hFF,8'hFF,8'hFF,8'hFF};
reg [7:0] port_dip[8]  = '{8'h80,8'h80,8'h80,8'h80,8'h80,8'h80,8'h80,8'h80};
wire [7:0] map_idx8  = ioctl_addr[7:0] - 8'd20;    // bytes 20-83  -> 0-63
wire [7:0] perm_idx8 = ioctl_addr[7:0] - 8'd84;    // bytes 84-147 -> 0-63
wire [7:0] cfg_idx8  = ioctl_addr[7:0] - 8'd148;   // bytes 148-163 -> 0-15
wire [5:0] map_idx   = map_idx8[5:0];
wire [5:0] perm_idx  = perm_idx8[5:0];
wire [2:0] idle_idx  = ioctl_addr[2:0] - 3'd4;     // bytes 4-11  -> 0-7
wire [2:0] dip_idx   = ioctl_addr[2:0] - 3'd4;     // bytes 12-19 -> 0-7
reg  [2:0] dip_bit[64];
initial for (int i = 0; i < 64; i++) dip_bit[i] = i % 8;
initial for (int i = 0; i < 64; i++) in_map[i] = 6'd0;

always @(posedge CLK_SYS) begin
    if (ioctl_wr && ioctl_index == 8'd1) begin
        if (ioctl_addr >= 25'd84 && ioctl_addr < 25'd148) dip_bit[perm_idx] <= ioctl_dout[2:0];
        if (ioctl_addr == 25'd0) game_var   <= ioctl_dout;
        if (ioctl_addr == 25'd1) game_flags <= ioctl_dout;
        if (ioctl_addr >= 25'd4  && ioctl_addr < 25'd12) port_idle[idle_idx] <= ioctl_dout;
        if (ioctl_addr >= 25'd12 && ioctl_addr < 25'd20) port_dip[dip_idx]   <= ioctl_dout;
        if (ioctl_addr >= 25'd20 && ioctl_addr < 25'd84) in_map[map_idx] <= ioctl_dout[5:0];
        if (ioctl_addr >= 25'd148 && ioctl_addr < 25'd164) cfg[cfg_idx8[3:0]] <= ioctl_dout;
    end
end

wire game_vert = game_flags[4];
wire vert_view = game_vert & ~status[12];

wire [1:0] ar = status[9:8];

wire        art_fb;
wire        art_wait, art_avail;
wire [11:0] art_cw, art_ch;
assign VIDEO_ARX = (!ar) ? (art_fb ? art_cw : vert_view ? 12'd3 : 12'd4) : (ar - 1'd1);
assign VIDEO_ARY = (!ar) ? (art_fb ? art_ch : vert_view ? 12'd4 : 12'd3) : 12'd0;

// Status bit layout kept the same as the Gottlieb core
`include "build_id.v"
localparam CONF_STR = {
	"MCR;;",
	"P1,Video Options;",
	"P1O89,Aspect Ratio,Original,Full screen,[ARC1],[ARC2];",
	"P1OC,Orientation,Vert,Horz;",
	"P1OM,Flip Screen,Off,On;",
	"P1O[40:37],H Position (CRT),0,+1,+2,+3,+4,+5,+6,+7,-8,-7,-6,-5,-4,-3,-2,-1;",
	"P1O[44:41],V Position (CRT),0,+1,+2,+3,+4,+5,+6,+7,-8,-7,-6,-5,-4,-3,-2,-1;",
	"P1OGI,Scandoubler Fx,None,HQ2x,CRT 25%,CRT 50%,CRT 75%;",
	"-;",
	"H1P2,Game Options;",
	"H2P2-,Artwork (MAME layout views);",
	"H2P2O[53:50],View,Off,View 1,View 2,View 3,View 4,View 5,View 6,View 7,View 8,View 9,View 10,View 11,View 12,View 13,View 14,View 15;",
	"H2P2O[54],Backdrop,On,Off;",
	"H2P2O[55],Overlay,On,Off;",
	"H2P2O[56],Bezel,On,Off;",
	"H2P2O[57],Control Panel,On,Off;",
	"H2P2O[58],Side Art,On,Off;",
	"H2P2O[59],Zoom to Screen,Off,On;",
	"H2P2-;",
	"H3P2O[47:45],Dial Sensitivity,1.0x,0.75x,0.5x,0.25x,0.125x,1.25x,1.5x,2.0x;",
	"H3P2O[48],Dial Direction,Normal,Reversed;",
	"H3P2O[49],Analog Stick as Dial,Rate,Wheel;",
	"-;",
	"P3,Pause Options;",
	"P3OJ,Pause when OSD is open,On,Off;",
	"P3OK,Dim video after 10s,On,Off;",
	"-;",
	"H4S0,WAV,Tape;",
	"H4-;",
	"OR,Autosave NVRAM,On,Off;",
	"-;",
	"DIP;",
	"-;",
	"R0,Reset;",
	"J1,Button 1,Button 2,Button 3,Button 4,Coin,Start 1P,Start 2P,Pause,Button 5,Button 6,Button 7,Button 8,Service Mode,Service,Tilt,Key In,Key Out,Payout,Door 1 Open,Door 1 Lock,Door 2 Open,Door 2 Lock;",
	"jn,A,B,X,Y,Select,Start,R,L;",
	"V,v",`BUILD_DATE
};

// analog devices per player (MCR dials, trackballs, sticks, wheels: rtl/dispatcher/mcr_inputs.sv)
wire [15:0] lstick [4], rstick [4];
wire  [7:0] paddle [4];
wire  [8:0] spinner [4];
wire [24:0] ps2_mouse;
wire        no_analog = (cfg[5] == 8'd0) && (cfg[6] == 8'd0) && (cfg[7] == 8'd0);   // hides Game Options

// tape deck (Journey, Two Tigers): rtl/dispatcher/mcr_tape.sv; power-on reset only, so a game reset keeps the tape
wire        tape_game, tape_run;
wire        tape_mounted, tape_rd, tape_ack;
wire [63:0] tape_size;
wire [31:0] tape_lba [1];
wire [13:0] tape_baddr;                      // hps_io byte address (one 512-byte block per request: [8:0])
wire  [7:0] tape_bdout;
wire        tape_bwr;
wire [15:0] tape_l, tape_r;

hps_io #(.CONF_STR(CONF_STR)) hps_io
(
	.clk_sys(CLK_SYS),
	.HPS_BUS(HPS_BUS),
	.EXT_BUS(),
	.gamma_bus(gamma_bus),
	.direct_video(direct_video),
	.video_rotated(video_rotated),

	.forced_scandoubler(forced_scandoubler),

	.buttons(buttons),
	.status(status),
	.status_menumask({~tape_game, no_analog, ~art_avail, no_analog & ~art_avail, direct_video}),

	.ioctl_download(ioctl_download),
	.ioctl_upload(ioctl_upload),
	.ioctl_upload_req(ioctl_upload_req),
	.ioctl_din(ioctl_din),
	.ioctl_wr(ioctl_wr),
	.ioctl_addr(ioctl_addr27),
	.ioctl_dout(ioctl_dout),
	.ioctl_index(ioctl_index),
	.ioctl_wait(art_wait),

	.joystick_0(joystick_0),
	.joystick_1(joystick_1),
	.joystick_2(joystick_2),
	.joystick_3(joystick_3),
	.joystick_l_analog_0(lstick[0]), .joystick_l_analog_1(lstick[1]),
	.joystick_l_analog_2(lstick[2]), .joystick_l_analog_3(lstick[3]),
	.joystick_r_analog_0(rstick[0]), .joystick_r_analog_1(rstick[1]),
	.joystick_r_analog_2(rstick[2]), .joystick_r_analog_3(rstick[3]),
	.paddle_0(paddle[0]), .paddle_1(paddle[1]), .paddle_2(paddle[2]), .paddle_3(paddle[3]),
	.spinner_0(spinner[0]), .spinner_1(spinner[1]), .spinner_2(spinner[2]), .spinner_3(spinner[3]),
	.ps2_mouse(ps2_mouse),
	.ps2_key(ps2_key),

	// tape deck: slot 0 = the tape (mono or stereo WAV)
	.img_mounted(tape_mounted),
	.img_readonly(),
	.img_size(tape_size),
	.sd_lba(tape_lba),
	.sd_blk_cnt('{6'd0}),
	.sd_rd(tape_rd),
	.sd_wr(1'b0),
	.sd_ack(tape_ack),
	.sd_buff_addr(tape_baddr),
	.sd_buff_dout(tape_bdout),
	.sd_buff_din('{8'd0}),
	.sd_buff_wr(tape_bwr)
);

////////////////////   CLOCKS   ///////////////////

pll pll
(
	.refclk(CLK_50M),
	.rst(0),
	.outclk_0(CLK_SYS),
	.reconfig_to_pll(reconfig_to_pll),
	.reconfig_from_pll(reconfig_from_pll),
	.locked(locked)
);

wire [63:0] reconfig_to_pll;
wire [63:0] reconfig_from_pll;
wire        cfg_waitrequest;

pll_cfg pll_cfg
(
	.mgmt_clk(CLK_50M),
	.mgmt_reset(0),
	.mgmt_waitrequest(cfg_waitrequest),
	.mgmt_read(0),
	.mgmt_readdata(),
	.mgmt_write(0),
	.mgmt_address(0),
	.mgmt_writedata(0),
	.reconfig_to_pll(reconfig_to_pll),
	.reconfig_from_pll(reconfig_from_pll)
);

// Hold the board in reset until the PLL is locked and the ROM download has finished
wire reset = RESET | status[0] | buttons[1] | ioctl_download | ~locked;

///////////////////         Keyboard           //////////////////

// controllers.sv ctl_keyboard (keys act on press): kb [0] up [1] down [2] left [3] right [4] ctrl [5] alt [6] 1 [7] 2
// [8] 5 [9] 6 [10] 9 [11] T [12] P; kbx [0] 9 / F2 test switch (last key event wins), [1] 8 service credit, Draw Poker
// (default keys) [2] Q key in, [3] W key out, [4] 4 payout, [5] A door 1 open, [6] S door 1 lock, [7] D door 2 open,
// [8] F door 2 lock
wire [12:0] kb;
wire  [8:0] kbx;
ctl_keyboard #(.NX(10), .NXO(9), .XKEYS({24'h10_2B_08, 24'h10_23_07, 24'h10_1B_06, 24'h10_1C_05, 24'h10_25_04,
                                         24'h10_1D_03, 24'h10_15_02, 24'h10_3E_01, 24'h10_06_00, 24'h10_46_00})) u_kb
(
	.clk(CLK_SYS), .ps2_key(ps2_key), .pause(pause_cpu), .kb(kb), .kbx(kbx)
);
wire kb_up    = kb[0];
wire kb_down  = kb[1];
wire kb_left  = kb[2];
wire kb_right = kb[3];
wire kb_pause = kb[12];
wire kb_service = kbx[0], kb_service1 = kbx[1];
wire kb_keyin  = kbx[2], kb_keyout = kbx[3], kb_payout = kbx[4];
wire kb_door1o = kbx[5], kb_door1l = kbx[6], kb_door2o = kbx[7], kb_door2l = kbx[8];

//////////////////  Arcade Buttons/Interfaces   ///////////////////////////

// Joystick bits: 0 R, 1 L, 2 D, 3 U, 4-7 Btn 1-4, 8 Coin, 9 Start 1P, 10 Start 2P, 11 Pause, 12-15 Btn 5-8,
// player 1 only: 16 Service Mode, 17 Service, 18 Tilt, 19 Key In, 20 Key Out, 21 Payout, 22-25 Door 1 Open / Lock,
// Door 2 Open / Lock (operator inputs: unmapped pad slots, OR'd with their keyboard keys)
wire [9:0] op_pad = joystick_0[25:16];
wire [3:0] dir1_raw = {joystick_0[3] | kb_up, joystick_0[2] | kb_down, joystick_0[1] | kb_left, joystick_0[0] | kb_right};
wire [3:0] dir2_raw = joystick_1[3:0];
wire [3:0] dir1, dir2;   // {U, D, L, R}

// 4-way restriction via ctl_joy4way (MRA byte 1 bit 0)
ctl_joy4way u_joy4way_1(.clk(CLK_SYS), .en(game_flags[0]), .in(dir1_raw), .out(dir1));
ctl_joy4way u_joy4way_2(.clk(CLK_SYS), .en(game_flags[0]), .in(dir2_raw), .out(dir2));

wire m_pause = joystick_0[11] | kb_pause;

// Right analog stick as 4 directions {U, D, L, R} via ctl_stick_dirs MODE 1 (dominant axis >= 64)
wire [3:0] rs_dir [2];
ctl_stick_dirs #(.MODE(1), .THRESH(7'd64)) u_rs_dir0(.stick(rstick[0]), .dir(rs_dir[0]));
ctl_stick_dirs #(.MODE(1), .THRESH(7'd64)) u_rs_dir1(.stick(rstick[1]), .dir(rs_dir[1]));

// Control ids 0-23 and 32-35 via ctl_ids; id 22 keeps MCR's 9 / F2 test switch; ids 24-31 and 36+
// stay core-specific (tools/mra_cfg.py numbering)
/* verilator lint_off UNUSED */
wire [35:0] ids;                                    // ids[22] (9 only) replaced by kb_service (9 or F2)
/* verilator lint_on UNUSED */
ctl_ids u_ids(.joy0(joystick_0[15:0]), .joy1(joystick_1), .kb(kb), .dir1(dir1), .dir2(dir2),
	.coin1(joystick_0[8] | kb[8]), .coin2(joystick_1[8] | kb[9]), .coin3(joystick_2[8]), .ctl(ids));
wire [63:0] ctl =
{
	4'd0,                                           // 63-60 reserved
	kb_door2l | op_pad[9], kb_door2o | op_pad[8],   // 59-58 Draw Poker door 2 lock / open
	kb_door1l | op_pad[7], kb_door1o | op_pad[6],   // 57-56 Draw Poker door 1 lock / open
	kb_payout | op_pad[5], kb_keyout | op_pad[4],   // 55-54 Draw Poker payout, key out
	kb_keyin | op_pad[3],                           // 53 Draw Poker key in
	joystick_0[15:14],                              // 52-51 P1 Btn 8-7
	joystick_3[5:4],                                // 50-49 P4 Btn 2-1
	joystick_2[5],                                  // 48 P3 Btn 2
	kb_service1 | op_pad[1],                        // 47 service credit
	1'b0,                                           // 46 reserved
	joystick_3[9],                                  // 45 start 4
	joystick_3[8],                                  // 44 coin 4
	joystick_2[9],                                  // 43 start 3
	joystick_2[4],                                  // 42 P3 Btn 1
	joystick_2[0], joystick_2[1], joystick_2[2], joystick_2[3],   // 41 P3 R, 40 L, 39 D, 38 U
	2'd0,                                           // 37-36 reserved
	ids[35:32],                                     // 35-34 P2 Btn 6-5, 33-32 P1 Btn 6-5
	rs_dir[1][0], rs_dir[1][1], rs_dir[1][2], rs_dir[1][3],   // 31 P2 right stick R, 30 L, 29 D, 28 U
	rs_dir[0][0], rs_dir[0][1], rs_dir[0][2], rs_dir[0][3],   // 27 P1 right stick R, 26 L, 25 D, 24 U (Wacko fire)
	ids[23],                                        // 23 coin 3
	kb_service | op_pad[0],                         // 22 service (test switch: 9 or F2)
	ids[21] | op_pad[2],                            // 21 tilt
	ids[20:0]                                       // 20-19 starts, 18-17 coins, 16-1 pads, 0 none
};

// DIP switches arrive from the OSD via ioctl index 254
reg [7:0] dip_sw[8] = '{8'hFF,8'hFF,8'hFF,8'hFF,8'h00,8'h00,8'h00,8'h00};
always @(posedge CLK_SYS) begin
	if (ioctl_wr && (ioctl_index == 8'd254) && !ioctl_addr[24:3])
		dip_sw[ioctl_addr[2:0]] <= ioctl_dout;
end

// MRA input map -> board input ports (controllers.sv ctl_port_map, registered): port_dip[p][7] = 1 takes the idle byte,
// else DIP byte port_dip[p][2:0] bit dip_bit[]; a pressed control (id in_map[]) inverts the bit
wire  [7:0] in_port[8];
wire [63:0] pm_idle, pm_sel, pm_dips, pm_ports;
wire [511:0] pm_map;
wire [191:0] pm_dbit;
genvar pm_p, pm_b;
generate
	for (pm_p = 0; pm_p < 8; pm_p = pm_p + 1) begin : g_pm
		assign pm_idle[pm_p*8 +: 8] = port_idle[pm_p];
		assign pm_sel[pm_p*8 +: 8]  = port_dip[pm_p];
		assign pm_dips[pm_p*8 +: 8] = dip_sw[pm_p];
		assign in_port[pm_p]        = pm_ports[pm_p*8 +: 8];
		for (pm_b = 0; pm_b < 8; pm_b = pm_b + 1) begin : g_b
			assign pm_map[(pm_p*8 + pm_b)*8 +: 8]  = {2'b00, in_map[pm_p*8 + pm_b]};
			assign pm_dbit[(pm_p*8 + pm_b)*3 +: 3] = dip_bit[pm_p*8 + pm_b];
		end
	end
endgenerate
ctl_port_map #(.NP(8), .IDW(6), .BASE_MODE(2)) u_ports
(
	.clk(CLK_SYS), .idle(pm_idle), .in_map(pm_map), .dips(32'd0), .port_sel(pm_sel), .dip_bytes(pm_dips),
	.dip_bit(pm_dbit), .ctl(ctl), .ovr_mask(64'd0), .ovr_val(64'd0), .ports(pm_ports)
);

// PAUSE SYSTEM
wire [23:0] rgb_out;
pause #(8,8,8,80) pause
(
	.*,
	.clk_sys(CLK_SYS),
	.user_button(m_pause),
	.pause_request(1'b0),
	.options(~status[20:19])
);

///////////////                 Video                  ////////////////

wire hs, vs;
wire [7:0] r, g, b;
wire ce_pix;

// Artwork (OSD Game Options page) between the board and pause: native composite on the core
// video (one pixel late), the full view through the DDR3 framebuffer on HDMI. The 512 x 480i picture goes to DDR3
// (artwork GDDR / ILACE: plane G, both fields woven, full colour). Everything on CLK_SYS (40 MHz).
wire        bd_hs, bd_vs, bd_hbl, bd_vbl;
wire  [7:0] bd_r, bd_g, bd_b;
wire        art_run, art_ddr;
wire [31:0] art_fb_base;
wire  [7:0] art_burstcnt, art_be;
wire [28:0] art_addr;
wire [63:0] art_din;
wire        art_rd, art_we;
artwork #(.IDX(8'd5), .GDDR(1'b1), .ILACE(1'b1)) artwork
(
	.clk(CLK_SYS),
	.sel(status[53:50]), .layer_off({status[57], status[56:54]}), .side_off(status[58]), .zoom(status[59]),
	.crt_flip(status[22]), .hdmi_flip(1'b0), .turn(status[12]), .avail(art_avail),
	.hdmi_w(HDMI_WIDTH), .hdmi_h(HDMI_HEIGHT),
	.ioctl_download(ioctl_download), .ioctl_index(ioctl_index), .ioctl_wr(ioctl_wr),
	.ioctl_addr(ioctl_addr27), .ioctl_dout(ioctl_dout), .ioctl_wait(art_wait),
	.ce_pix(ce_pix),
	.hs_in(bd_hs), .vs_in(bd_vs), .hblank_in(bd_hbl), .vblank_in(bd_vbl), .field(video_field), .rgb_in({bd_r, bd_g, bd_b}),
	.hs_out(hs), .vs_out(vs), .hblank_out(hblank), .vblank_out(vblank), .rgb_out({r, g, b}),
	.running(art_run), .ddr_owner(art_ddr), .canvas_w(art_cw), .canvas_h(art_ch),
	.fb_base(art_fb_base), .fb_vbl(FB_VBL),
	.DDRAM_CLK(), .DDRAM_BUSY(DDRAM_BUSY), .DDRAM_BURSTCNT(art_burstcnt), .DDRAM_ADDR(art_addr),
	.DDRAM_DOUT(DDRAM_DOUT), .DDRAM_DOUT_READY(DDRAM_DOUT_READY), .DDRAM_RD(art_rd),
	.DDRAM_DIN(art_din), .DDRAM_BE(art_be), .DDRAM_WE(art_we)
);
assign art_fb = art_run & ~direct_video;

wire rotate_ccw = ~game_flags[7];  // ROT270 sets rotate CCW, ROT90 sets CW
wire no_rotate  = ~game_vert | status[12] | direct_video;
// Vertical sets on HDMI: our own turn that stays interlaced (each field writes only its own lines of the turned
// picture, the other lines keep the previous field), fed by the board's raw picture. Flip Screen is the board's own
// mirror (crt_flip), so the framebuffer never flips.
assign video_rotated = ~no_rotate;
wire        sr_fb_en, sr_rd, sr_we;
wire  [4:0] sr_fb_format;
wire [11:0] sr_fb_w, sr_fb_h;
wire [31:0] sr_fb_base;
wire [13:0] sr_fb_stride;
wire  [7:0] sr_burstcnt, sr_be;
wire [28:0] sr_addr;
wire [63:0] sr_din;
mcr_field_rotate field_rotate
(
	.clk(CLK_SYS), .ce_pix(ce_pix),
	.r(bd_r), .g(bd_g), .b(bd_b), .hblank(bd_hbl), .vblank(bd_vbl), .vs(bd_vs), .field(video_field),
	.rotate_ccw(rotate_ccw), .no_rotate(no_rotate),
	.FB_EN(sr_fb_en), .FB_FORMAT(sr_fb_format), .FB_WIDTH(sr_fb_w), .FB_HEIGHT(sr_fb_h),
	.FB_BASE(sr_fb_base), .FB_STRIDE(sr_fb_stride), .FB_VBL(FB_VBL),
	.DDRAM_BUSY(DDRAM_BUSY | art_ddr), .DDRAM_BURSTCNT(sr_burstcnt), .DDRAM_ADDR(sr_addr), .DDRAM_DIN(sr_din),
	.DDRAM_BE(sr_be), .DDRAM_WE(sr_we), .DDRAM_RD(sr_rd)
);

// the artwork takes the framebuffer while it draws, and DDR3 while it loads or draws
assign FB_EN     = art_fb | sr_fb_en;
assign FB_FORMAT = art_fb ? 5'b00110  : sr_fb_format;
assign FB_WIDTH  = art_fb ? art_cw    : sr_fb_w;
assign FB_HEIGHT = art_fb ? art_ch    : sr_fb_h;
assign FB_BASE   = art_fb ? art_fb_base : sr_fb_base;
assign FB_STRIDE = art_fb ? 14'd8192  : sr_fb_stride;
assign DDRAM_CLK      = CLK_SYS;
assign DDRAM_BURSTCNT = art_ddr ? art_burstcnt : sr_burstcnt;
assign DDRAM_ADDR     = art_ddr ? art_addr : sr_addr;
assign DDRAM_DIN      = art_ddr ? art_din : sr_din;
assign DDRAM_BE       = art_ddr ? art_be : sr_be;
assign DDRAM_WE       = art_ddr ? art_we : sr_we;
assign DDRAM_RD       = art_ddr ? art_rd : sr_rd;

arcade_video #(512,24) arcade_video
(
	.*,

	.clk_video(CLK_SYS),

	.RGB_in(rgb_out),
	.HBlank(hblank),
	.VBlank(vblank),
	.HSync(hs),
	.VSync(vs),

	.fx(status[18:16])
);

///////////////                 Tape                   ////////////////

mcr_tape #(.CLK_HZ(80_000_000), .AW(13)) tape
(
	.clk(CLK_SYS), .reset(RESET), .pause(pause_cpu), .run(tape_run),
	.img_mounted(tape_mounted), .img_size(tape_size), .sd_lba(tape_lba[0]), .sd_rd(tape_rd), .sd_ack(tape_ack),
	.sd_buff_addr(tape_baddr[8:0]), .sd_buff_dout(tape_bdout), .sd_buff_wr(tape_bwr),
	.out_l(tape_l), .out_r(tape_r)
);

///////////////                 Board                  ////////////////

wire [7:0] op0;

ballymidwaymcr_dispatcher board
(
	.clk(CLK_SYS),
	.reset(reset),
	.pause(pause_cpu),

	.cfg_cpu(cfg[0]),
	.cfg_spr(cfg[1]),
	.cfg_snd(cfg[2]),
	.cfg_io(cfg[3]),
	.cfg_xoffs(cfg[4]),

	.ip0(in_port[0]),
	.ip1(in_port[1]),
	.ip2(in_port[2]),
	.ip3(in_port[3]),
	.ip4(in_port[4]),
	.ssio_dip(in_port[5]),
	.p24(in_port[6]),
	.p2c(in_port[7]),

	.an_desc('{cfg[5], cfg[6], cfg[7]}),
	.an_min(cfg[8]),
	.an_max(cfg[9]),
	.an_sens('{cfg[10], cfg[11], cfg[12]}),
	.an_keyd('{cfg[13], cfg[14], cfg[15]}),
	.osd_sens(status[47:45]),
	.osd_rev(status[48]),
	.osd_wheel(status[49]),
	.spinner(spinner),
	.paddle(paddle),
	.lstick(lstick),
	.rstick(rstick),
	.mouse(ps2_mouse),
	.dpad('{{dir1[3], dir1[2], dir1[1], dir1[0]}, {dir2[3], dir2[2], dir2[1], dir2[0]},
	        joystick_2[3:0], joystick_3[3:0]}),

	.ioctl_addr(ioctl_addr),
	.ioctl_dout(ioctl_dout),
	.ioctl_wr0(ioctl_wr & (ioctl_index == 8'd0)),

	// NVRAM (MRA <nvram index="4" size="2048">): loaded with the MRA, saved when the OSD opens / closes
	.nv_addr(ioctl_addr[10:0]),
	.nv_din(ioctl_dout),
	.nv_we(ioctl_download & ioctl_wr & (ioctl_index == 8'd4)),
	.nv_dout(ioctl_din),

	.crt_flip(status[22]),                     // Flip Screen: XOR the game's cocktail flip in the board scanout
	// byte 1 mirrors are on the screen after the vertical-game axis swap; the board mirrors the raw picture, which
	// screen_rotate then turns, so a vertical set's screen X mirror is the board's Y mirror and vice versa
	.mirror_x(game_vert ? game_flags[2] : game_flags[1]),
	.mirror_y(game_vert ? game_flags[1] : game_flags[2]),
	.h_adj(status[40:37]),
	.v_adj(status[44:41]),

	.ce_pix(ce_pix),
	.video_r(bd_r),
	.video_g(bd_g),
	.video_b(bd_b),
	.video_hs(bd_hs),
	.video_vs(bd_vs),
	.video_hblank(bd_hbl),
	.video_vblank(bd_vbl),
	.video_field(video_field),

	.audio_l(audio_l),
	.audio_r(audio_r),
	.op0(op0),
	.wd_reset(),
	.tape_game(tape_game),
	.tape_run(tape_run),
	.tape_l(tape_l),
	.tape_r(tape_r)
);

assign ioctl_upload_req = ~status[27] & ~ioctl_download;

endmodule


