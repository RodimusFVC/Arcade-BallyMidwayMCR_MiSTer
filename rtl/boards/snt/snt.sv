//============================================================================
//
//  Bally Squawk n Talk sound board (Discs of Tron Environmental)
//  Based on MAME shared/ballysound.cpp (Mike Harris, Quench, BSD-3-Clause)
//  Copyright (C) 2026 Rodimus
//
//  MC6802 (3.579545 MHz crystal, its 128-byte RAM at 0000-007F) with
//    PIA2 0080-0083 and PIA1 0090-0093 (mirror 0x4F6C: A15 = A13 = A12 = 0, A7 = 1, A4 = PIA select),
//    AD558 DAC write 1000 (mirror 0x40FF), ROM 8000-BFFF (mirror 0x4000; U2 8000-8FFF not fitted, reads 00).
//  PIA1: port A <-> TMS5200 data (write) / status (read), PB0 = /RS, PB1 = /WS, CA2 in = /READY, CB1 in = /INT.
//  PIA2: port A in = ~sound select & 0x1F (select = main board output port 4 D3-D0, through inverters),
//    CB1 = /D4 (the sound interrupt, through an inverter), CA2 out = board LED. IRQ = any PIA IRQ.
//  Audio: DAC x 0.75 through an RC high-pass (2 kohm, 2 uF: ~40 Hz) + the TMS5200 through an AC coupling; mono.
//  Bus timing as the Williams 6802 sound board: a write commits when its cycle ends, PIA reads strobe on the cycle.
//
//============================================================================

module snt
(
    input  logic        clk,                // 80 MHz
    input  logic        reset,
    input  logic        pause,

    input  logic  [7:0] op4,                // main board output port 4 latch

    output logic [16:0] rom_a,              // program in the sprite ROM block's top half (0x10000 + A13-A0)
    input  logic  [7:0] rom_d,

    output logic signed [15:0] audio,

    output chip_pool_pkg::m680x_i_t        m6800_i,
    input  chip_pool_pkg::m680x_o_t        m6800_o,
    output chip_pool_pkg::pia6821_i_t      pia1_i,
    input  chip_pool_pkg::pia6821_o_t      pia1_o,
    output chip_pool_pkg::pia6821_i_t      pia2_i,
    input  chip_pool_pkg::pia6821_o_t      pia2_o,
    output chip_pool_pkg::tms5220rsws_i_t  tms_i,
    input  chip_pool_pkg::tms5220rsws_o_t  tms_o
);

    // ------------------------------------------------------------ crystal enable: 3.579545 MHz from 80 MHz
    logic [26:0] acc = 27'd0;
    logic        tick = 1'b0;
    always_ff @(posedge clk) begin
        tick <= acc >= 27'd80_000_000 - 27'd3_579_545;
        acc  <= (acc >= 27'd80_000_000 - 27'd3_579_545) ? acc + 27'd3_579_545 - 27'd80_000_000 : acc + 27'd3_579_545;
    end
    wire cen = tick & ~pause;

    // ------------------------------------------------------------ CPU
    logic [15:0] a;
    logic  [7:0] cpu_do, cpu_di;
    logic        cpu_wr, irq;

    assign m6800_i.reset_n = ~reset;
    assign m6800_i.halt_n  = 1'b1;
    assign m6800_i.mr      = 1'b1;
    assign m6800_i.re      = 1'b1;
    assign m6800_i.irq_n   = ~irq;
    assign m6800_i.nmi_n   = 1'b1;                  // SW1 (board test switch): not wired
    assign m6800_i.irq2_n  = 1'b1;
    assign m6800_i.is3_n   = 1'b1;
    assign m6800_i.tin     = 1'b0;
    assign m6800_i.cen4    = cen;
    assign m6800_i.d       = cpu_di;
    assign m6800_i.rom_d   = 8'hFF;
    assign m6800_i.p1_in = 8'hFF;  assign m6800_i.p2_in = 8'hFF;  assign m6800_i.p3_in = 8'hFF;  assign m6800_i.p4_in = 8'hFF;
    assign m6800_i.p5_in = 8'hFF;  assign m6800_i.p6_in = 8'hFF;  assign m6800_i.p7_in = 8'hFF;

    // address / R/W held for the bus cycle; a write counts on an external (VMA) cycle only and commits when it ends
    wire   vma    = m6800_o.x_cs;
    assign cpu_wr = ~m6800_o.rw & vma;
    assign a      = m6800_o.a;
    assign cpu_do = m6800_o.dout;

    logic [15:0] wl_a = 16'd0, cmt_a = 16'd0;
    logic  [7:0] wl_d = 8'd0,  cmt_d = 8'd0;
    logic        wpend = 1'b0, cmt = 1'b0;
    always_ff @(posedge clk) begin
        cmt <= 1'b0;
        if (reset)
            wpend <= 1'b0;
        else if (cen) begin
            if (wpend && (!cpu_wr || a != wl_a)) begin
                cmt_a <= wl_a;
                cmt_d <= wl_d;
                cmt   <= 1'b1;
                wpend <= 1'b0;
            end
            if (cpu_wr) begin
                wl_a  <= a;
                wl_d  <= cpu_do;
                wpend <= 1'b1;
            end
        end
    end

    function automatic logic is_pia(input logic [15:0] x); is_pia = !x[15] && !x[13] && !x[12] && x[7]; endfunction
    function automatic logic is_dac(input logic [15:0] x); is_dac = !x[15] && !x[13] && x[12] && x[11:8] == 4'h0; endfunction
    wire rd_pia = vma && is_pia(a) && m6800_o.rw;
    wire rd_rom = a[15];
    wire wr_pia = cmt && is_pia(cmt_a);
    wire wr_dac = cmt && is_dac(cmt_a);

    assign rom_a = {3'b100, a[13:0]};

    // ------------------------------------------------------------ PIAs
    wire p1_sel = wr_pia ? cmt_a[4] : a[4];          // A4: 1 = PIA1 (0090), 0 = PIA2 (0080)
    wire [7:0] pb1 = (pia1_o.pb_o & pia1_o.pb_oe) | ~pia1_o.pb_oe;   // undriven pins pulled up
    wire [7:0] pa1 = (pia1_o.pa_o & pia1_o.pa_oe) | ~pia1_o.pa_oe;

    assign pia1_i.rst     = reset;
    assign pia1_i.ce      = (wr_pia & p1_sel) | (cen & rd_pia & p1_sel);
    assign pia1_i.cs      = (wr_pia | rd_pia) & p1_sel;
    assign pia1_i.rw      = ~wr_pia;
    assign pia1_i.rs      = wr_pia ? cmt_a[1:0] : a[1:0];
    assign pia1_i.din     = cmt_d;
    assign pia1_i.pa_i    = tms_o.d_out;
    assign pia1_i.pa_pins = 1'b0;
    assign pia1_i.ca1     = 1'b1;
    assign pia1_i.ca2_i   = tms_o.ready_n;
    assign pia1_i.pb_i    = 8'hFF;
    assign pia1_i.cb1     = tms_o.int_n;
    assign pia1_i.cb2_i   = 1'b1;

    assign pia2_i.rst     = reset;
    assign pia2_i.ce      = (wr_pia & ~p1_sel) | (cen & rd_pia & ~p1_sel);
    assign pia2_i.cs      = (wr_pia | rd_pia) & ~p1_sel;
    assign pia2_i.rw      = ~wr_pia;
    assign pia2_i.rs      = wr_pia ? cmt_a[1:0] : a[1:0];
    assign pia2_i.din     = cmt_d;
    assign pia2_i.pa_i    = {3'b000, 1'b1, ~op4[3:0]};
    assign pia2_i.pa_pins = 1'b0;
    assign pia2_i.ca1     = 1'b1;
    assign pia2_i.ca2_i   = 1'b1;
    assign pia2_i.pb_i    = 8'hFF;
    assign pia2_i.cb1     = ~op4[4];
    assign pia2_i.cb2_i   = 1'b1;

    assign irq = pia1_o.irqa | pia1_o.irqb | pia2_o.irqa | pia2_o.irqb;

    // ------------------------------------------------------------ TMS5200 (pin front end in the pool)
    assign tms_i.reset = reset;
    assign tms_i.pause = pause;
    assign tms_i.rs_n  = pb1[0];
    assign tms_i.ws_n  = pb1[1];
    assign tms_i.d_in  = pa1;

    always_comb begin
        if (rd_pia)      cpu_di = p1_sel ? pia1_o.dout : pia2_o.dout;
        else if (rd_rom) cpu_di = rom_d;
        else             cpu_di = 8'hFF;
    end

    // ------------------------------------------------------------ audio
    logic [7:0] dac = 8'h80;
    always_ff @(posedge clk) if (reset) dac <= 8'h80; else if (wr_dac) dac <= cmt_d;

    // DAC x 0.75, full swing = +-12288; RC high-pass ~40 Hz at the crystal rate: lp += (x - lp) / 2^14 (~35 Hz)
    wire signed [15:0] dac_s = $signed({~dac[7], dac[6:0], 8'd0}) >>> 1;        // +-16384
    wire signed [15:0] dac_m = dac_s - (dac_s >>> 2);                            // x 0.75
    // speech: AC coupling, same high-pass
    wire signed [15:0] spk   = $signed(tms_o.audio) >>> 1;                        // +-16384
    logic signed [31:0] lp_d = 32'sd0, lp_s = 32'sd0;
    always_ff @(posedge clk) begin
        if (reset) begin
            lp_d <= 32'sd0; lp_s <= 32'sd0;
        end else if (tick) begin
            lp_d <= lp_d + (($signed({dac_m, 16'd0}) - lp_d) >>> 14);
            lp_s <= lp_s + (($signed({spk, 16'd0}) - lp_s) >>> 14);
        end
    end
    wire signed [15:0] lpd_hi = lp_d[31:16];                                     // part-selects are unsigned:
    wire signed [15:0] lps_hi = lp_s[31:16];                                     // read them back as signed
    wire signed [17:0] mix = 18'(dac_m) - 18'(lpd_hi) + 18'(spk) - 18'(lps_hi);
    assign audio = (mix > 18'sd32767) ? 16'sd32767 : (mix < -18'sd32768) ? -16'sd32768 : mix[15:0];

endmodule
