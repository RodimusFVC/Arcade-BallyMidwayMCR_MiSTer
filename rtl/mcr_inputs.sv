//============================================================================
//
//  MCR analog controls and per-game input handlers 
//  Based on MAME bally/mcr.cpp, emu/ioport.cpp (Aaron Giles, BSD-3-Clause)
//  Copyright (C) 2026 Rodimus
//
//  The board ports arrive as bytes built from the MRA input map (digital controls, DIPs, analog rest values).
//  Here the analog fields are filled in (cfg bytes 153-163, tools/mra_cfg.py) and the per-game custom handlers applied
//  per game I/O id (cfg byte 151):
//    1 Solar Fox: IP0 / IP1 player mux on output port 0 D6        2 Kick: 4-bit dial, cocktail dial in IP1 high nibble
//    3 Draw Poker: coin-in release / hopper / coin-drop switches   4 Wacko: trackball mux on output port 4 D0
//    6 Kozmik Kroozr: dial bits 7-4 in IP1 bits 6, 2-0            9 Demolition Derby: 4 wheels, mux on output port 4 D6 / D7
//  Dials and trackballs are IPT_DIAL counters (ctl_dial_mame); analog sticks (IPT_AD_STICK) are absolute.
//
//============================================================================




module mcr_inputs
(
    input             clk,
    input             reset,
    input             pause,          // pause_cpu: dials / AD sticks hold (controllers.sv v2 pause rule)
    input             frame,          // once per game frame (30 Hz)
    input             fld_tick,       // once per field (60 Hz): Draw Poker timers

    input       [7:0] io_id,          // cfg byte 151
    input       [7:0] an_desc [3],    // cfg bytes 153-155: slots IP1, IP2, IP4
    input       [7:0] an_min,         // cfg byte 156
    input       [7:0] an_max,         // cfg byte 157
    input       [7:0] an_sens [3],    // cfg bytes 158-160
    input       [7:0] an_keyd [3],    // cfg bytes 161-163

    input       [2:0] osd_sens,
    input             osd_rev,
    input             osd_wheel,

    input       [8:0] spinner [4],
    input       [7:0] paddle [4],
    input      [15:0] lstick [4],     // {Y, X} signed
    input      [15:0] rstick [4],
    input      [24:0] mouse,          // hps_io ps2_mouse
    input       [3:0] dpad [4],       // {U, D, L, R}

    input       [7:0] op0,
    input       [7:0] op4,
    input       [7:0] dp_out,         // Draw Poker output port 34

    input       [7:0] ip0_i, ip1_i, ip2_i, ip4_i,
    output reg  [7:0] ip0, ip1, ip2, ip4
);

    // ------------------------------------------------------------ axis parameters: the slot that names the axis
    wire [2:0] t0 = an_desc[0][2:0], t1 = an_desc[1][2:0], t2 = an_desc[2][2:0];
    wire [1:0] xs = (t0 == 3'd1 || t0 == 3'd2) ? 2'd0 : (t1 == 3'd1 || t1 == 3'd2) ? 2'd1 : 2'd2;
    wire [1:0] ys = (t0 == 3'd3) ? 2'd0 : (t1 == 3'd3) ? 2'd1 : 2'd2;
    wire       steer = an_desc[xs][7];                       // dial / trackball on the right stick

    // Mouse via ctl_mouse (X right +, Y down +; 9-bit deltas), dials / trackballs
    // via ctl_dial_mame (analog_field model)
    wire       mouse_ev;
    /* verilator lint_off UNUSED */
    wire [9:0] mouse_dx10, mouse_dy10;                       // bit 9 unused (9-bit fields here)
    wire [2:0] mouse_btn;
    /* verilator lint_on UNUSED */
    ctl_mouse u_mouse(.clk(clk), .ps2_mouse(mouse), .ev(mouse_ev), .dx(mouse_dx10), .dy(mouse_dy10), .btn(mouse_btn));
    wire [8:0] mouse_x  = mouse_dx10[8:0];
    wire [8:0] mouse_y  = mouse_dy10[8:0];

    // ------------------------------------------------------------ dial / trackball X (P1-P4), trackball Y (P1-P2)
    wire [7:0] dx [4];
    wire [7:0] dy [2];
    genvar p;
    generate
        for (p = 0; p < 4; p = p + 1) begin : g_x
            wire [15:0] st = steer ? rstick[p] : lstick[p];
            ctl_dial_mame ax
            (
                .clk(clk), .reset(reset), .pause(pause), .frame(frame), .sens(an_sens[xs]), .keyd(an_keyd[xs]),
                .reverse(an_desc[xs][4] ^ osd_rev), .osd_sens(osd_sens), .wheel(osd_wheel),
                .spinner(spinner[p]), .mouse_ev(mouse_ev && p == 0), .mouse_d(mouse_x), .stick(st[7:0]),
                .paddle(paddle[p]), .use_paddle(!steer),
                .dec(!steer && dpad[p][1]), .inc(!steer && dpad[p][0]), .pos(dx[p])
            );
        end
        for (p = 0; p < 2; p = p + 1) begin : g_y
            wire [15:0] st = steer ? rstick[p] : lstick[p];
            ctl_dial_mame ay
            (
                .clk(clk), .reset(reset), .pause(pause), .frame(frame), .sens(an_sens[ys]), .keyd(an_keyd[ys]),
                .reverse(an_desc[ys][4] ^ osd_rev), .osd_sens(osd_sens), .wheel(osd_wheel),
                .spinner(9'd0), .mouse_ev(mouse_ev && p == 0), .mouse_d(mouse_y), .stick(st[15:8]),
                .paddle(8'h80), .use_paddle(1'b0),
                .dec(!steer && dpad[p][3]), .inc(!steer && dpad[p][2]), .pos(dy[p])
            );
        end
    endgenerate

    // Analog stick (IPT_AD_STICK, absolute), P1-P2, via ctl_ad_stick: rest + stick * (max - rest) / 128
    // or * (rest - min) / 128; a held D-pad moves key delta per frame towards the end, back to rest when released
    wire [7:0] rest_x [2], rest_y [2];
    wire [7:0] adx [2], ady [2];
    wire [1:0] sxs = (t0 == 3'd4) ? 2'd0 : (t1 == 3'd4) ? 2'd1 : 2'd2;
    wire [1:0] sys = (t0 == 3'd5) ? 2'd0 : (t1 == 3'd5) ? 2'd1 : 2'd2;
    wire [7:0] kx = an_keyd[sxs], ky = an_keyd[sys];
    generate
        for (p = 0; p < 2; p = p + 1) begin : g_ad
            ctl_ad_stick #(.DZ(7'd4)) sx
            (
                .clk(clk), .reset(reset), .pause(pause), .tick(frame), .rest(rest_x[p]), .lo(an_min), .hi(an_max),
                .keyd(kx), .stick(lstick[p][7:0]), .inc(dpad[p][0]), .dec(dpad[p][1]), .val(adx[p])
            );
            ctl_ad_stick #(.DZ(7'd4)) sy
            (
                .clk(clk), .reset(reset), .pause(pause), .tick(frame), .rest(rest_y[p]), .lo(an_min), .hi(an_max),
                .keyd(ky), .stick(lstick[p][15:8]), .inc(dpad[p][2]), .dec(dpad[p][3]), .val(ady[p])
            );
        end
    endgenerate

    // ------------------------------------------------------------ slot values
    // rest value of each stick axis = the slot that carries it
    function automatic [7:0] rest_of(input [2:0] typ, input pl);
        rest_of = (t0 == typ && an_desc[0][3] == pl) ? ip1_i : (t1 == typ && an_desc[1][3] == pl) ? ip2_i :
                  (t2 == typ && an_desc[2][3] == pl) ? ip4_i : 8'h80;
    endfunction
    assign rest_x[0] = rest_of(3'd4, 1'b0); assign rest_x[1] = rest_of(3'd4, 1'b1);
    assign rest_y[0] = rest_of(3'd5, 1'b0); assign rest_y[1] = rest_of(3'd5, 1'b1);

    wire wacko_mux = (io_id == 8'd4) && op4[0];               // Wacko: cocktail trackball

    function automatic [7:0] axis(input [7:0] d);
        reg pl;
        begin
            pl = d[3] | wacko_mux;
            case (d[2:0])
                3'd1, 3'd2: axis = dx[{1'b0, pl}];
                3'd3:       axis = dy[pl];
                3'd4:       axis = adx[pl];
                3'd5:       axis = ady[pl];
                default:    axis = 8'h00;
            endcase
        end
    endfunction

    function automatic [7:0] merge(input [7:0] port, input [7:0] d);
        reg [7:0] m;
        begin
            m = 8'hFF >> d[6:5];
            merge = (d[2:0] == 3'd0) ? port : ((port & ~m) | (axis(d) & m));
        end
    endfunction

    // ------------------------------------------------------------ Draw Poker coin mechanism
    // coin-in: the release switch reads closed for 100 ms once the coin leaves the hit switch (the hit handler runs
    // on newval = 1, the active-low bit going high); hopper: 500 ms after output 34 D6 rises,
    // the coin-out switch toggles (100 ms closed, 250 ms open) while D6 stays set
    reg       coin_d = 1'b1, cs1 = 1'b0, cs3 = 1'b0, hop_d = 1'b0;
    reg [4:0] coin_t = 5'd0, hop_t = 5'd0;
    always @(posedge clk) begin
        if (reset) begin
            cs1 <= 1'b0; cs3 <= 1'b0; coin_t <= 5'd0; hop_t <= 5'd0; coin_d <= 1'b1; hop_d <= 1'b0;
        end else begin
            coin_d <= ip0_i[0];
            hop_d  <= dp_out[6];
            if (!coin_d && ip0_i[0]) begin cs1 <= 1'b1; coin_t <= 5'd6; end
            else if (fld_tick && coin_t != 5'd0) begin
                coin_t <= coin_t - 5'd1;
                if (coin_t == 5'd1) cs1 <= 1'b0;
            end
            if (dp_out[6] && !hop_d) hop_t <= 5'd30;
            else if (!dp_out[6]) begin cs3 <= 1'b0; hop_t <= 5'd0; end
            else if (fld_tick && hop_t != 5'd0) begin
                hop_t <= hop_t - 5'd1;
                if (hop_t == 5'd1) begin cs3 <= ~cs3; hop_t <= cs3 ? 5'd15 : 5'd6; end
            end
        end
    end

    // ------------------------------------------------------------ Demolition Derby wheel mux
    reg dd_mux = 1'b0;
    always @(posedge clk) begin
        if (reset)        dd_mux <= 1'b0;
        else if (op4[7])  dd_mux <= 1'b0;
        else if (op4[6])  dd_mux <= 1'b1;
    end

    // ------------------------------------------------------------ ports
    wire [7:0] kd = axis(an_desc[0]);                         // Kroozr / Kick slot 0 dial
    always @(*) begin
        ip0 = ip0_i;
        ip1 = merge(ip1_i, an_desc[0]);
        ip2 = merge(ip2_i, an_desc[1]);
        ip4 = merge(ip4_i, an_desc[2]);
        case (io_id)
            8'd1: begin                                       // Solar Fox (IP0 / IP1 player mux)
                if (op0[6]) begin
                    ip0 = ip0_i | 8'h08;
                    ip1 = ip1_i | 8'hF0;
                end else begin
                    ip0 = (ip0_i & ~8'h1C) | 8'h08 | ((ip0_i & 8'h08) >> 1) | ((ip2_i & 8'h01) << 4);
                    ip1 = (ip1_i >> 4) | 8'hF0;
                end
            end
            8'd2: begin                                       // Kick: dial low nibble, cocktail dial high nibble
                ip1 = {an_desc[1][2:0] != 3'd0 ? dx[1][3:0] : 4'hF, kd[3:0]};
                ip2 = ip2_i;
            end
            8'd3: ip0 = {~ip0_i[6], ip0_i[6:4], ~cs3, 1'b1, ~cs1, ip0_i[0]};   // Draw Poker
            8'd6: ip1 = (ip1_i & ~8'h47) | {1'b0, kd[7], 3'b000, kd[6:4]};     // Kozmik Kroozr
            8'd9: begin                                       // Demolition Derby: wheel (inverted) in bits 7-2
                ip1 = {~(dd_mux ? dx[2][5:0] : dx[0][5:0]), ip1_i[1:0]};
                ip2 = {~(dd_mux ? dx[3][5:0] : dx[1][5:0]), ip2_i[1:0]};
            end
            default: ;
        endcase
    end

endmodule
