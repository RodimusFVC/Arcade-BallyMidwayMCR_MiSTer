//============================================================================
//
//  Bally Midway MCR I / II / III board dispatcher
//  Copyright (C) 2026 Rodimus
//
//  One rbf for every bally/mcr.cpp set; the board set is chosen at run time by MRA index-1 bytes 148-157
//  (tools/mra_cfg.py). Shared CPUs / sound chips and ROM storage live here (chip pool convention,
//  rtl/chip_pool_pkg.sv); boards in rtl/boards/ drive them through bus ports.
//
//  Boards so far: CPU board (90009 / 90010 / 91490 decode, timing, background, palette), 91399 and 91464 sprite boards, SSIO.
//
//  Clock: clk = 80 MHz. ce_pix = clk / 8 = 10 MHz (board 9.984 MHz), ce_cpu = clk / 32 = 2.5 MHz (2.496), 91490:
//  clk / 16 = 5 MHz;
//  SSIO: ce_8m = clk / 10 = 8 MHz, ce_2m = clk / 40 = 2 MHz (16 MHz crystal / 2, / 8).
//
//  ioctl index 0 (tools/gen_mra.py): 00000 main CPU (64K) | 10000 SSIO (16K) | 14000 lamp PROM | 14040 SSIO PROM |
//                                     18000 background (32K) | 20000 sprites (128K) | 40000 SNT / TCS (32K)
//
//============================================================================

module ballymidwaymcr_dispatcher
(
    input             clk,
    input             reset,
    input             pause,

    input       [7:0] cfg_cpu,        // byte 148: 0 = 90009, 1 = 90010, 2 = 91475, 3 = 91490
    input       [7:0] cfg_spr,        // byte 149
    input       [7:0] cfg_snd,        // byte 150
    input       [7:0] cfg_io,         // byte 151
    input       [7:0] cfg_xoffs,      // byte 152: sprite X offsets, gfx ROM sizes

    input       [7:0] ip0, ip1, ip2, ip3, ip4,
    input       [7:0] ssio_dip,       // SSIO DIP switch block (sound CPU F000)
    input       [7:0] p24, p2c,       // Draw Poker extra ports

    // analog controls (rtl/dispatcher/mcr_inputs.sv): cfg bytes 153-163, OSD options, MiSTer devices per player
    input       [7:0] an_desc [3],
    input       [7:0] an_min, an_max,
    input       [7:0] an_sens [3],
    input       [7:0] an_keyd [3],
    input       [2:0] osd_sens,
    input             osd_rev,
    input             osd_wheel,
    input       [8:0] spinner [4],
    input       [7:0] paddle [4],
    input      [15:0] lstick [4],
    input      [15:0] rstick [4],
    input      [24:0] mouse,
    input       [3:0] dpad [4],       // {U, D, L, R}

    input      [24:0] ioctl_addr,
    input       [7:0] ioctl_dout,
    input             ioctl_wr0,

    input      [10:0] nv_addr,
    input       [7:0] nv_din,
    input             nv_we,
    output      [7:0] nv_dout,

    input             crt_flip,
    input             mirror_x,       // cfg byte 1 [1]
    input             mirror_y,       // cfg byte 1 [2]
    input       [3:0] h_adj,
    input       [3:0] v_adj,

    output            ce_pix,
    output      [7:0] video_r,
    output      [7:0] video_g,
    output      [7:0] video_b,
    output            video_hs,
    output            video_vs,
    output            video_hblank,
    output            video_vblank,
    output            video_field,

    output     [15:0] audio_l,
    output     [15:0] audio_r,
    output      [7:0] op0,
    output            wd_reset,

    // tape deck (rtl/dispatcher/mcr_tape.sv): Journey cassette motor = op4 D0, Two Tigers 8-track = op4 D1
    output            tape_game,
    output            tape_run,
    input      [15:0] tape_l,
    input      [15:0] tape_r
);

    // ------------------------------------------------------------ clock enables
    reg [4:0] phase = 5'd0;
    always @(posedge clk) phase <= phase + 5'd1;
    assign ce_pix     = (phase[2:0] == 3'd7);
    wire   ce_cpu     = (cfg_cpu[1:0] == 2'd3) ? (phase[3:0] == 4'd15) : (phase == 5'd31);

    reg [5:0] sphase = 6'd0;                       // SSIO: 80 MHz / 40
    always @(posedge clk) sphase <= (sphase == 6'd39) ? 6'd0 : sphase + 6'd1;
    wire   ce_8m      = (sphase == 6'd9) || (sphase == 6'd19) || (sphase == 6'd29) || (sphase == 6'd39);
    wire   ce_2m      = (sphase == 6'd39);

    /////////////////////////////  Shared CPU / sound chip pool  /////////////////////////////

    // Main Z80: every CPU board (90009, 90010, 91475, 91490). RESET_n on the bus: the board watchdog resets it.
    chip_pool_pkg::z80r_i_t cpu_z80_0_i, z80_0_i;
    chip_pool_pkg::z80r_o_t z80_0_o;
    assign z80_0_i = cpu_z80_0_i;

    wire [15:0] z80_0_a;
    wire  [7:0] z80_0_do;
    wire        z80_0_m1_n, z80_0_mreq_n, z80_0_iorq_n, z80_0_rd_n, z80_0_wr_n, z80_0_rfsh_n;

    t80sv_T80s #(.Mode(0), .T2Write(1), .IOWait(1)) z80_0
    (
        .RESET_n(~reset & z80_0_i.reset_n), .CLK(clk), .CEN(z80_0_i.ce), .WAIT_n(1'b1), .INT_n(z80_0_i.int_n), .NMI_n(z80_0_i.nmi_n), .BUSRQ_n(1'b1),
        .M1_n(z80_0_m1_n), .MREQ_n(z80_0_mreq_n), .IORQ_n(z80_0_iorq_n), .RD_n(z80_0_rd_n), .WR_n(z80_0_wr_n), .RFSH_n(z80_0_rfsh_n),
        .HALT_n(), .BUSAK_n(), .A(z80_0_a), .DI(z80_0_i.di), .DO(z80_0_do)
    );

    assign z80_0_o.a = z80_0_a;           assign z80_0_o.dout = z80_0_do;
    assign z80_0_o.m1_n = z80_0_m1_n;     assign z80_0_o.mreq_n = z80_0_mreq_n; assign z80_0_o.iorq_n = z80_0_iorq_n;
    assign z80_0_o.rd_n = z80_0_rd_n;     assign z80_0_o.wr_n = z80_0_wr_n;     assign z80_0_o.rfsh_n = z80_0_rfsh_n;

    // Sound Z80: SSIO (all sets; held in reset where the SSIO CPU is not fitted)
    chip_pool_pkg::z80r_i_t ssio_z80_1_i, z80_1_i;
    chip_pool_pkg::z80r_o_t z80_1_o;
    assign z80_1_i = ssio_z80_1_i;

    wire [15:0] z80_1_a;
    wire  [7:0] z80_1_do;
    wire        z80_1_m1_n, z80_1_mreq_n, z80_1_iorq_n, z80_1_rd_n, z80_1_wr_n, z80_1_rfsh_n;

    t80sv_T80s #(.Mode(0), .T2Write(1), .IOWait(1)) z80_1
    (
        .RESET_n(~reset & z80_1_i.reset_n), .CLK(clk), .CEN(z80_1_i.ce), .WAIT_n(1'b1), .INT_n(z80_1_i.int_n), .NMI_n(z80_1_i.nmi_n), .BUSRQ_n(1'b1),
        .M1_n(z80_1_m1_n), .MREQ_n(z80_1_mreq_n), .IORQ_n(z80_1_iorq_n), .RD_n(z80_1_rd_n), .WR_n(z80_1_wr_n), .RFSH_n(z80_1_rfsh_n),
        .HALT_n(), .BUSAK_n(), .A(z80_1_a), .DI(z80_1_i.di), .DO(z80_1_do)
    );

    assign z80_1_o.a = z80_1_a;           assign z80_1_o.dout = z80_1_do;
    assign z80_1_o.m1_n = z80_1_m1_n;     assign z80_1_o.mreq_n = z80_1_mreq_n; assign z80_1_o.iorq_n = z80_1_iorq_n;
    assign z80_1_o.rd_n = z80_1_rd_n;     assign z80_1_o.wr_n = z80_1_wr_n;     assign z80_1_o.rfsh_n = z80_1_rfsh_n;

    // AY-3-8910 x2: SSIO (AY0 left, AY1 right; default output tables = 1 kOhm loads, no port read callbacks)
    // ctc_0: Z80 CTC on the CPU board's bus (TRG1 = its own ZC/TO0, TRG2 VBLANK, TRG3 "493")
    chip_pool_pkg::z80ctc_i_t ctc_0_i;
    chip_pool_pkg::z80ctc_o_t ctc_0_o;
    z80ctc ctc_0
    (
        .clk(clk), .reset_n(ctc_0_i.reset_n), .ce(ctc_0_i.ce),
        .wr_stb(ctc_0_i.wr_stb), .wsel(ctc_0_i.wsel), .wdata(ctc_0_i.wdata), .rsel(ctc_0_i.rsel), .dout(ctc_0_o.dout),
        .trg(ctc_0_i.trg), .trg_en(ctc_0_i.trg_en),
        .inta(ctc_0_i.inta), .reti(ctc_0_i.reti), .int_n(ctc_0_o.int_n), .ack_vector(ctc_0_o.ack_vector), .zc_to(ctc_0_o.zc_to),
        .iei(~ctc_0_i.iei_n), .ieo(ctc_0_o.ieo), .ack_oe(ctc_0_o.ack_oe)
    );

    chip_pool_pkg::ay8910_i_t [1:0] ssio_ay_i, ay_i;
    chip_pool_pkg::ay8910_o_t [1:0] ay_o;
    assign ay_i = ssio_ay_i;

    genvar ai;
    generate
        for (ai = 0; ai < 2; ai = ai + 1) begin : g_ay
            ay8910sv_fleet ay (.clk(clk), .i(ay_i[ai]), .o(ay_o[ai]));
        end
    endgenerate

    // Turbo Cheap Squeak CPU: MC6809E (E / Q levels from the board), chips-repo m6809sv
    chip_pool_pkg::m6809_i_t m6809_0_i;
    chip_pool_pkg::m6809_o_t m6809_0_o;
    m6809sv #(.MODEL("MC6809E")) m6809_0
    (
        .clk(clk), .cen4(1'b0), .e_in(m6809_0_i.e), .q_in(m6809_0_i.q), .reset_n(m6809_0_i.reset_n),
        .halt_n(m6809_0_i.halt_n), .nmi_n(m6809_0_i.nmi_n), .firq_n(m6809_0_i.firq_n), .irq_n(m6809_0_i.irq_n),
        .mrdy(1'b1), .dmabreq_n(1'b1), .tsc(1'b0), .d(m6809_0_i.d),
        .a(m6809_0_o.a), .dout(m6809_0_o.dout), .rw(m6809_0_o.rw), .ba(m6809_0_o.ba), .bs(m6809_0_o.bs),
        .e(m6809_0_o.e), .q(m6809_0_o.q), .lic(m6809_0_o.lic), .avma(m6809_0_o.avma),
        .busy(m6809_0_o.busy), .drive(m6809_0_o.drive)
    );

    // PIAs (chips-repo pia6821): pia6821_0 = the Turbo Cheap Squeak's or Squawk n Talk PIA1 (never in one set),
    // pia6821_1 = Squawk n Talk PIA2
    chip_pool_pkg::pia6821_i_t pia6821_i [2];
    chip_pool_pkg::pia6821_o_t pia6821_o [2];
    chip_pool_pkg::pia6821_i_t pia6821_0_i, pia6821_1_i;
    chip_pool_pkg::pia6821_o_t pia6821_0_o, pia6821_1_o;
    assign pia6821_i[0] = pia6821_0_i;  assign pia6821_i[1] = pia6821_1_i;
    assign pia6821_0_o = pia6821_o[0];  assign pia6821_1_o = pia6821_o[1];
    genvar gpi;
    generate
        for (gpi = 0; gpi < 2; gpi = gpi + 1) begin : g_pia6821
            pia6821 u
            (
                .clk(clk), .rst(pia6821_i[gpi].rst), .ce(pia6821_i[gpi].ce), .cs(pia6821_i[gpi].cs), .rw(pia6821_i[gpi].rw),
                .rs(pia6821_i[gpi].rs), .din(pia6821_i[gpi].din), .dout(pia6821_o[gpi].dout),
                .irqa(pia6821_o[gpi].irqa), .irqb(pia6821_o[gpi].irqb),
                .pa_i(pia6821_i[gpi].pa_i), .pa_pins(pia6821_i[gpi].pa_pins), .pa_o(pia6821_o[gpi].pa_o), .pa_oe(pia6821_o[gpi].pa_oe),
                .ca1(pia6821_i[gpi].ca1), .ca2_i(pia6821_i[gpi].ca2_i), .ca2_o(pia6821_o[gpi].ca2_o), .ca2_oe(pia6821_o[gpi].ca2_oe),
                .pb_i(pia6821_i[gpi].pb_i), .pb_o(pia6821_o[gpi].pb_o), .pb_oe(pia6821_o[gpi].pb_oe),
                .cb1(pia6821_i[gpi].cb1), .cb2_i(pia6821_i[gpi].cb2_i), .cb2_o(pia6821_o[gpi].cb2_o), .cb2_oe(pia6821_o[gpi].cb2_oe)
            );
        end
    endgenerate

    // Squawk n Talk CPU: MC6802 (its 128-byte RAM inside), chips-repo m6800sv
    chip_pool_pkg::m680x_i_t m6800_0_i;
    chip_pool_pkg::m680x_o_t m6800_0_o;
    m6800sv #(.MODEL("MC6802")) m6800_0
    (
        .clk(clk), .cen4(m6800_0_i.cen4), .reset_n(m6800_0_i.reset_n), .halt_n(m6800_0_i.halt_n),
        .mr(m6800_0_i.mr), .re(m6800_0_i.re), .irq_n(m6800_0_i.irq_n), .nmi_n(m6800_0_i.nmi_n),
        .d(m6800_0_i.d), .a(m6800_0_o.a), .dout(m6800_0_o.dout), .rw(m6800_0_o.rw), .vma(m6800_0_o.vma),
        .ba(m6800_0_o.ba), .e(m6800_0_o.e), .q(m6800_0_o.q), .x_cs(m6800_0_o.x_cs), .rom_a(), .rom_d(8'hFF),
        .p1_in(8'hFF), .p2_in(5'h1F), .p3_in(8'hFF), .p4_in(8'hFF), .is3_n(1'b1), .p1_out(), .p1_ddr(), .p2_out(),
        .p2_ddr(), .p3_out(), .p3_ddr(), .p4_out(), .p4_ddr(), .os3_n(), .mode()
    );
    assign m6800_0_o.os3_n = 1'b1;  assign m6800_0_o.rom_a = '0;
    assign m6800_0_o.p1_out = 8'h00;  assign m6800_0_o.p2_out = 8'h00;  assign m6800_0_o.p3_out = 8'h00;
    assign m6800_0_o.p4_out = 8'h00;  assign m6800_0_o.p5_out = 8'h00;  assign m6800_0_o.p6_out = 8'h00;
    assign m6800_0_o.p7_out = 8'h00;  assign m6800_0_o.p1_ddr = 8'h00;  assign m6800_0_o.p2_ddr = 8'h00;
    assign m6800_0_o.p3_ddr = 8'h00;  assign m6800_0_o.p4_ddr = 8'h00;  assign m6800_0_o.p5_ddr = 8'h00;
    assign m6800_0_o.p6_ddr = 8'h00;  assign m6800_0_o.p7_ddr = 8'h00;

    // Squawk n Talk speech: TMS5200 at 640 kHz, chips-repo tms5220 behind its /RS /WS pin front end
    chip_pool_pkg::tms5220rsws_i_t tms5220rsws_0_i;
    chip_pool_pkg::tms5220rsws_o_t tms5220rsws_0_o;
    wire signed [15:0] tms5220rsws_0_audio;
    tms5220_rsws #(.CLK_HZ(80000000), .TMS_HZ(640000), .TMS5200(1'b1)) tms5220rsws_0
    (
        .clk(clk), .reset(tms5220rsws_0_i.reset), .pause(tms5220rsws_0_i.pause),
        .rs_n(tms5220rsws_0_i.rs_n), .ws_n(tms5220rsws_0_i.ws_n), .d_in(tms5220rsws_0_i.d_in), .d_out(tms5220rsws_0_o.d_out),
        .ready_n(tms5220rsws_0_o.ready_n), .int_n(tms5220rsws_0_o.int_n), .audio(tms5220rsws_0_audio)
    );
    assign tms5220rsws_0_o.audio = tms5220rsws_0_audio;

    /////////////////////////////  Shared ROM blocks  /////////////////////////////

    // rom0: main CPU program, ioctl 00000-0FFFF (port A loads, port B = CPU)
    wire        load_rom0 = ioctl_wr0 && (ioctl_addr[24:16] == 9'h000);
    wire [15:0] rom0_a;
    wire  [7:0] rom0_d;
    dpram_dc #(.widthad_a(16)) rom0
    (
        .clock_a(clk), .address_a(ioctl_addr[15:0]), .data_a(ioctl_dout), .wren_a(load_rom0), .q_a(),
        .clock_b(clk), .address_b(rom0_a), .data_b(8'h00), .wren_b(1'b0), .q_b(rom0_d)
    );

    // rom1: background tiles, ioctl 18000-1FFFF; port A is the second read port when not loading
    wire        load_rom1 = ioctl_wr0 && (ioctl_addr[24:15] == 10'b0000000011);
    wire [14:0] rom1_a, rom1b_a;
    wire  [7:0] rom1_d, rom1b_d;
    dpram_dc #(.widthad_a(15)) rom1
    (
        .clock_a(clk), .address_a(load_rom1 ? ioctl_addr[14:0] : rom1b_a), .data_a(ioctl_dout), .wren_a(load_rom1), .q_a(rom1b_d),
        .clock_b(clk), .address_b(rom1_a), .data_b(8'h00), .wren_b(1'b0), .q_b(rom1_d)
    );

    // rom2: SSIO program, ioctl 10000-13FFF (Demolition Derby: the Turbo Cheap Squeak program C000-FFFF)
    wire        load_rom2 = ioctl_wr0 && (ioctl_addr[24:14] == 11'd4);
    wire [13:0] rom2_a, ssio_rom2_a;
    ram_pool_pkg::pram_i_t ssio_pr5_i;
    wire [15:0] ssio_l, ssio_r;
    wire  [7:0] rom2_d;
    dpram_dc #(.widthad_a(14)) rom2
    (
        .clock_a(clk), .address_a(ioctl_addr[13:0]), .data_a(ioctl_dout), .wren_a(load_rom2), .q_a(),
        .clock_b(clk), .address_b(rom2_a), .data_b(8'h00), .wren_b(1'b0), .q_b(rom2_d)
    );

    // rom3: sprites, ioctl 20000-3FFFF; port A is the Squawk n Talk program port when not loading (its program sits in
    // the top half: 30000-3FFFF, the Squawk n Talk sets have 64K of sprites)
    wire        load_rom3 = ioctl_wr0 && (ioctl_addr[24:17] == 8'd1);
    wire [16:0] rom3_a, snt_rom_a;
    wire  [7:0] rom3_d, snt_rom_d;
    dpram_dc #(.widthad_a(17)) rom3
    (
        .clock_a(clk), .address_a(load_rom3 ? ioctl_addr[16:0] : snt_rom_a), .data_a(ioctl_dout), .wren_a(load_rom3), .q_a(snt_rom_d),
        .clock_b(clk), .address_b(rom3_a), .data_b(8'h00), .wren_b(1'b0), .q_b(rom3_d)
    );

    /////////////////////////////  Boards  /////////////////////////////

    wire [31:0] ssio_cmd;
    wire  [7:0] op4, ssio_status;
    wire        cpu_wd;
    wire  [9:0] ras_h;
    wire  [7:0] ras_line;
    wire        ras_field;
    wire  [8:0] spr_ra, spr_ra_99, spr_ra_64;
    wire  [7:0] spr_rd;
    wire [16:0] rom3_a_99, rom3_a_64;
    wire  [3:0] spix_99;
    wire  [7:0] spix_64;
    wire        spr_64 = cfg_spr[0];
    wire  [7:0] spix   = spr_64 ? spix_64 : {4'h0, spix_99};
    assign spr_ra = spr_64 ? spr_ra_64 : spr_ra_99;
    assign rom3_a = spr_64 ? rom3_a_64 : rom3_a_99;

    // ------------------------------------------------------------ inputs: analog fields + per-game handlers
    wire [7:0] dp_out;
    wire [7:0] gip0, gip1, gip2, gip4;
    reg        vbl_d = 1'b0;
    always @(posedge clk) vbl_d <= video_vblank;
    wire       fld_tick = video_vblank && !vbl_d;
    mcr_inputs inputs
    (
        .clk(clk), .reset(reset), .pause(pause), .frame(fld_tick && video_field), .fld_tick(fld_tick),
        .io_id(cfg_io), .an_desc(an_desc), .an_min(an_min), .an_max(an_max), .an_sens(an_sens), .an_keyd(an_keyd),
        .osd_sens(osd_sens), .osd_rev(osd_rev), .osd_wheel(osd_wheel),
        .spinner(spinner), .paddle(paddle), .lstick(lstick), .rstick(rstick), .mouse(mouse), .dpad(dpad),
        .op0(op0), .op4(op4), .dp_out(dp_out),
        .ip0_i(ip0), .ip1_i(ip1), .ip2_i(ip2), .ip4_i(ip4),
        .ip0(gip0), .ip1(gip1), .ip2(gip2), .ip4(gip4)
    );

    // Board RAM pool: 0 / 1 palette low / high 64, 2 battery RAM 2K, 3 sprite RAM 512, 4 video RAM 2K (CPU board),
    // 5 sound RAM 2K (SSIO 1K, or the Turbo Cheap Squeak 2K: never both)
    function automatic int ram_aw(input int n);
        return (n < 2) ? 6 : (n == 2 || n == 4 || n == 5) ? 11 : 9;
    endfunction
    ram_pool_pkg::pram_i_t [5:0] pool_i;
    ram_pool_pkg::pram_o_t [5:0] pool_o;
    genvar pi;
    generate
        for (pi = 0; pi < 6; pi = pi + 1) begin : g_ram
            localparam int AW = ram_aw(pi);
            dpram_dc #(.widthad_a(AW)) ram
            (
                .clock_a(clk), .wren_a(pool_i[pi].a_we), .address_a(pool_i[pi].a_addr[AW-1:0]), .data_a(pool_i[pi].a_d), .q_a(pool_o[pi].a_q),
                .clock_b(clk), .wren_b(pool_i[pi].b_we), .address_b(pool_i[pi].b_addr[AW-1:0]), .data_b(pool_i[pi].b_d), .q_b(pool_o[pi].b_q)
            );
        end
    endgenerate

    mcr_cpu cpu
    (
        .clk(clk), .reset(reset), .pause(pause), .ce_cpu(ce_cpu), .ce_pix(ce_pix), .pix_phase(phase[2:0]),
        .board(cfg_cpu[1:0]), .dpoker(cfg_io == 8'd3), .twotiger(cfg_io == 8'd5), .spr_91464(spr_64), .bg32k(cfg_xoffs[3]),
        .z80_0_i(cpu_z80_0_i), .z80_0_o(z80_0_o), .ctc_0_i(ctc_0_i), .ctc_0_o(ctc_0_o),
        .rom0_a(rom0_a), .rom0_d(rom0_d), .rom1_a(rom1_a), .rom1_d(rom1_d), .rom1b_a(rom1b_a), .rom1b_d(rom1b_d),
        .ip0(gip0), .ip1(gip1), .ip2(gip2), .ip3(ip3), .ip4(gip4),
        .ssio_status(ssio_status), .p24(p24), .p2c(p2c), .dp_out(dp_out),
        .ssio_cmd(ssio_cmd), .op0(op0), .op4(op4),
        .nv_addr(nv_addr), .nv_din(nv_din), .nv_we(nv_we), .nv_dout(nv_dout),
        .crt_flip(crt_flip), .mirror_x(mirror_x), .mirror_y(mirror_y), .h_adj(h_adj), .v_adj(v_adj),
        .ras_h(ras_h), .ras_line(ras_line), .ras_field(ras_field), .spr_ra(spr_ra), .spr_rd(spr_rd), .spix(spix),
        .pr_i(pool_i[4:0]), .pr_o(pool_o[4:0]),
        .video_r(video_r), .video_g(video_g), .video_b(video_b),
        .video_hs(video_hs), .video_vs(video_vs), .video_hblank(video_hblank), .video_vblank(video_vblank),
        .video_field(video_field),
        .wd_reset(cpu_wd)
    );
    assign wd_reset = cpu_wd;

    // sprite line buffers: one pair, used by whichever sprite board the set has (the other's writes are dropped)
    wire [8:0] lb_aa_99 [2], lb_ab_99 [2], lb_aa_64 [2], lb_ab_64 [2];
    wire [7:0] lb_db_99 [2], lb_db_64 [2], lb_qa [2];
    wire       lb_we_99 [2], lb_we_64 [2];
    genvar li;
    generate
        for (li = 0; li < 2; li = li + 1) begin : g_lb
            dpram_dc #(.widthad_a(9)) lb
            (
                .clock_a(clk), .address_a(spr_64 ? lb_aa_64[li] : lb_aa_99[li]), .data_a(8'h00), .wren_a(1'b0),
                .q_a(lb_qa[li]),
                .clock_b(clk), .address_b(spr_64 ? lb_ab_64[li] : lb_ab_99[li]),
                .data_b(spr_64 ? lb_db_64[li] : lb_db_99[li]), .wren_b(spr_64 ? lb_we_64[li] : lb_we_99[li]), .q_b()
            );
        end
    endgenerate

    vgen_91399 vgen
    (
        .clk(clk), .reset(reset), .ce_pix(ce_pix), .pix_phase(phase[2:0]),
        .h(ras_h), .line(ras_line), .field(ras_field), .cocktail(op0[6]), .flip_x(crt_flip ^ mirror_x), .flip_y(crt_flip ^ mirror_y), .xoffs(cfg_xoffs[1:0]),
        .spr_a(spr_ra_99), .spr_d(spr_rd), .rom_a(rom3_a_99), .rom_d(rom3_d), .spix(spix_99),
        .lb_aa(lb_aa_99), .lb_qa(lb_qa), .lb_ab(lb_ab_99), .lb_db(lb_db_99), .lb_web(lb_we_99)
    );

    vgen_91464 vgen3
    (
        .clk(clk), .reset(reset), .ce_pix(ce_pix), .pix_phase(phase[2:0]),
        .h(ras_h), .line(ras_line), .field(ras_field), .cocktail(op0[6]), .flip_x(crt_flip ^ mirror_x), .flip_y(crt_flip ^ mirror_y), .rom128(cfg_xoffs[5]),
        .spr_a(spr_ra_64), .spr_d(spr_rd), .rom_a(rom3_a_64), .rom_d(rom3_d), .spix(spix_64),
        .lb_aa(lb_aa_64), .lb_qa(lb_qa), .lb_ab(lb_ab_64), .lb_db(lb_db_64), .lb_web(lb_we_64)
    );

    ssio ssio
    (
        .clk(clk), .reset(reset | cpu_wd), .pause(pause), .run(cfg_snd[0]), .ce_cpu(ce_2m), .ce_8m(ce_8m),
        .z80_1_i(ssio_z80_1_i), .z80_1_o(z80_1_o), .ay_i(ssio_ay_i), .ay_o(ay_o),
        .rom2_a(ssio_rom2_a), .rom2_d(rom2_d),
        .pr_i(ssio_pr5_i), .pr_o(pool_o[5]),
        .prom_we(ioctl_wr0 && (ioctl_addr[24:5] == 20'h00A02)), .prom_a(ioctl_addr[4:0]), .prom_d(ioctl_dout),
        .cmd(ssio_cmd), .status(ssio_status), .dip(ssio_dip),
        .audio_l(ssio_l), .audio_r(ssio_r)
    );

    // Turbo Cheap Squeak (cfg byte 150 [2], Demolition Derby): its program sits in the SSIO ROM block and its RAM in
    // the SSIO RAM block (the game's SSIO Z80 has no program); mono to both channels
    wire               tcs = cfg_snd[2];
    wire        [13:0] tcs_rom_a;
    wire signed [15:0] tcs_audio;
    ram_pool_pkg::pram_i_t tcs_pr5_i;
    tcs tcs_board
    (
        .clk(clk), .reset(reset | cpu_wd | ~tcs), .pause(pause), .op4(op4),
        .rom_a(tcs_rom_a), .rom_d(rom2_d), .audio(tcs_audio),
        .m6809_i(m6809_0_i), .m6809_o(m6809_0_o), .pia_i(tcs_pia_i), .pia_o(pia6821_0_o),
        .pr_i(tcs_pr5_i), .pr_o(pool_o[5])
    );
    assign rom2_a     = tcs ? tcs_rom_a : ssio_rom2_a;
    assign pool_i[5]  = tcs ? tcs_pr5_i : ssio_pr5_i;

    // Squawk n Talk (cfg byte 150 [1], Discs of Tron Environmental): mono, added to the SSIO's two channels
    wire               snt = cfg_snd[1];
    wire signed [15:0] snt_audio;
    chip_pool_pkg::pia6821_i_t tcs_pia_i, snt_pia1_i;
    snt snt_board
    (
        .clk(clk), .reset(reset | cpu_wd | ~snt), .pause(pause), .op4(op4),
        .rom_a(snt_rom_a), .rom_d(snt_rom_d), .audio(snt_audio),
        .m6800_i(m6800_0_i), .m6800_o(m6800_0_o), .pia1_i(snt_pia1_i), .pia1_o(pia6821_0_o),
        .pia2_i(pia6821_1_i), .pia2_o(pia6821_1_o), .tms_i(tms5220rsws_0_i), .tms_o(tms5220rsws_0_o)
    );
    assign pia6821_0_i = tcs ? tcs_pia_i : snt_pia1_i;

    function automatic [15:0] sat_add(input [15:0] x, input signed [15:0] y);
        logic signed [16:0] s;
        s = 17'($signed(x)) + 17'(y);
        sat_add = (s > 17'sd32767) ? 16'h7FFF : (s < -17'sd32768) ? 16'h8000 : s[15:0];
    endfunction
    wire [15:0] brd_l = tcs ? tcs_audio : snt ? sat_add(ssio_l, snt_audio) : ssio_l;
    wire [15:0] brd_r = tcs ? tcs_audio : snt ? sat_add(ssio_r, snt_audio) : ssio_r;

    // tape at a quarter of full scale against the SSIO's full scale
    wire journey_io = cfg_io == 8'd7, twotiger_io = cfg_io == 8'd5;
    assign tape_game  = journey_io | twotiger_io;
    assign tape_run   = (journey_io & op4[0]) | (twotiger_io & op4[1]);
    assign audio_l = tape_game ? sat_add(brd_l, $signed(tape_l) >>> 2) : brd_l;
    assign audio_r = tape_game ? sat_add(brd_r, $signed(tape_r) >>> 2) : brd_r;



endmodule
