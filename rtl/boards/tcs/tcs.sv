//============================================================================
//
//  Midway Turbo Cheap Squeak sound board (Demolition Derby)
//  Based on MAME bally/midway_sound.cpp (Aaron Giles, BSD-3-Clause)
//  Copyright (C) 2026 Rodimus
//
//  MC6809E at 2 MHz (8 MHz / 4): 2K RAM 0000-07FF (mirror to 3FFF), MC6821 PIA 4000-4003 (mirror to 7FFF; the board
//  wires RS1 = A0, RS0 = A1), ROM 8000-FFFF (the program fills C000-FFFF; 8000-BFFF reads 00).
//  Main board -> PIA: every write to SSIO output port 4 leaves data D4-D1 on port B inputs PB3-PB0 and /D0 on CA1.
//  PIA -> AD7533 10-bit DAC: PA7-PA0 = DAC bits 9-2, PB7-PB6 = bits 1-0. PIA IRQ A / B -> 6809 IRQ.
//  DAC filter (three LM359 stages): 1st-order low-pass 4912 Hz, 2nd-order 5311 Hz Q 1.609, 2nd-order 5405 Hz Q 0.625,
//  run at 500 kHz (80 MHz / 160) as a one-pole stage and two state-variable stages on one shared multiplier
//  (coefficients Q16), then a DC blocker (~10 Hz).
//  The game's SSIO Z80 has no program here, so the board uses the SSIO's ROM and RAM blocks (dispatcher).
//
//============================================================================

module tcs
(
    input  logic        clk,                // 80 MHz
    input  logic        reset,
    input  logic        pause,

    input  logic  [7:0] op4,                // SSIO output port 4 latch (the main board's command write)

    output logic [13:0] rom_a,              // program C000-FFFF in the SSIO ROM block
    input  logic  [7:0] rom_d,

    output logic signed [15:0] audio,

    output chip_pool_pkg::m6809_i_t    m6809_i,
    input  chip_pool_pkg::m6809_o_t    m6809_o,
    output chip_pool_pkg::pia6821_i_t  pia_i,
    input  chip_pool_pkg::pia6821_o_t  pia_o,
    output ram_pool_pkg::pram_i_t      pr_i,
    input  ram_pool_pkg::pram_o_t      pr_o
);

    // ------------------------------------------------------------ MC6809E E / Q: 40 clocks per E cycle (2 MHz)
    logic [5:0] ph = 6'd0;
    always_ff @(posedge clk) if (!pause) ph <= (ph == 6'd39) ? 6'd0 : ph + 6'd1;
    wire fall_q = !pause && ph == 6'd29;
    wire fall_e = !pause && ph == 6'd39;
    // each level falls on its pulse; Q rises 10 clk and E 20 clk after the E fall (a withheld fall = a held level)
    logic [5:0] eq_ph = 6'd63;
    logic       e_r = 1'b0, q_r = 1'b0;
    wire        e_lv = fall_e ? 1'b0 : (eq_ph == 6'd19) ? 1'b1 : e_r;
    wire        q_lv = fall_q ? 1'b0 : (eq_ph == 6'd9)  ? 1'b1 : q_r;
    always_ff @(posedge clk) begin
        e_r <= e_lv;  q_r <= q_lv;
        if (fall_e)              eq_ph <= 6'd0;
        else if (eq_ph != 6'd63) eq_ph <= eq_ph + 6'd1;
    end

    // ------------------------------------------------------------ CPU
    logic [15:0] a;
    logic  [7:0] cpu_do, cpu_di;
    logic        rnw;

    assign m6809_i.reset_n   = ~reset;
    assign m6809_i.halt_n    = 1'b1;
    assign m6809_i.cen4      = 1'b0;
    assign m6809_i.e         = e_lv;
    assign m6809_i.q         = q_lv;
    assign m6809_i.mrdy      = 1'b1;
    assign m6809_i.dmabreq_n = 1'b1;
    assign m6809_i.tsc       = 1'b0;
    assign m6809_i.irq_n     = ~(pia_o.irqa | pia_o.irqb);
    assign m6809_i.firq_n    = 1'b1;
    assign m6809_i.nmi_n     = 1'b1;
    assign m6809_i.d         = cpu_di;
    assign a      = m6809_o.a;
    assign cpu_do = m6809_o.dout;
    assign rnw    = m6809_o.rw;

    wire wr     = fall_e & ~rnw & ~reset;
    wire cs_ram = a[15:14] == 2'b00;
    wire cs_pia = a[15:14] == 2'b01;
    wire cs_rom = a[15:14] == 2'b11;

    // RAM: the SSIO RAM block (2K)
    assign pr_i.a_addr = {5'd0, a[10:0]};
    assign pr_i.a_d    = cpu_do;
    assign pr_i.a_we   = wr & cs_ram;
    assign pr_i.b_addr = 16'd0;
    assign pr_i.b_d    = 8'h00;
    assign pr_i.b_we   = 1'b0;

    assign rom_a = a[13:0];

    // ------------------------------------------------------------ PIA
    assign pia_i.rst     = reset;
    assign pia_i.ce      = fall_e & cs_pia & ~reset;
    assign pia_i.cs      = cs_pia;
    assign pia_i.rw      = rnw;
    assign pia_i.rs      = {a[0], a[1]};
    assign pia_i.din     = cpu_do;
    assign pia_i.pa_i    = 8'hFF;
    assign pia_i.pa_pins = 1'b0;
    assign pia_i.ca1     = ~op4[0];
    assign pia_i.ca2_i   = 1'b1;
    assign pia_i.pb_i    = {4'hF, op4[4:1]};
    assign pia_i.cb1     = 1'b1;
    assign pia_i.cb2_i   = 1'b1;

    always_comb begin
        cpu_di = 8'h00;                                   // 8000-BFFF: no ROM fitted
        if (cs_ram)      cpu_di = pr_o.a_q;
        else if (cs_pia) cpu_di = pia_o.dout;
        else if (cs_rom) cpu_di = rom_d;
    end

    // ------------------------------------------------------------ DAC + filter
    wire        [9:0] dac  = {pia_o.pa_o, pia_o.pb_o[7:6]};
    wire signed [10:0] dsx  = $signed({1'b0, dac}) - 11'sd512;                 // -512 .. 511
    wire signed [27:0] xin  = {{3{dsx[10]}}, dsx, 14'd0};                       // full scale = +-2^23 (8 fraction bits)

    localparam signed [17:0] A0 = 18'sd3923;                // one-pole 4912 Hz:      1 - exp(-2 pi fc / fs)
    localparam signed [17:0] F1 = 18'sd4373, Q1 = 18'sd40740;   // 5311 Hz, Q 1.609:  2 sin(pi fc / fs), 1 / Q
    localparam signed [17:0] F2 = 18'sd4450, Q2 = 18'sd104822;  // 5405 Hz, Q 0.625

    logic [7:0] div = 8'd0;
    logic [2:0] step = 3'd0;
    always_ff @(posedge clk) div <= (div == 8'd159) ? 8'd0 : div + 8'd1;
    wire tick = (div == 8'd159);

    logic signed [27:0] y0 = 28'sd0, lp1 = 28'sd0, bp1 = 28'sd0, hp1 = 28'sd0, lp2 = 28'sd0, bp2 = 28'sd0, hp2 = 28'sd0;
    logic signed [27:0] m_a;
    logic signed [17:0] m_b;
    always_comb begin
        case (step)
            3'd1:    begin m_a = xin - y0; m_b = A0; end
            3'd2:    begin m_a = bp1;      m_b = F1; end
            3'd3:    begin m_a = bp1;      m_b = Q1; end
            3'd4:    begin m_a = hp1;      m_b = F1; end
            3'd5:    begin m_a = bp2;      m_b = F2; end
            3'd6:    begin m_a = bp2;      m_b = Q2; end
            default: begin m_a = hp2;      m_b = F2; end
        endcase
    end
    wire signed [45:0] prod = m_a * m_b;
    wire signed [27:0] p    = 28'(prod >>> 16);

    always_ff @(posedge clk) begin
        if (reset) begin
            step <= 3'd0;
            y0 <= 28'sd0; lp1 <= 28'sd0; bp1 <= 28'sd0; hp1 <= 28'sd0; lp2 <= 28'sd0; bp2 <= 28'sd0; hp2 <= 28'sd0;
        end else begin
            if (tick)              step <= 3'd1;
            else if (step != 3'd0) step <= (step == 3'd7) ? 3'd0 : step + 3'd1;
            case (step)
                3'd1: y0  <= y0 + p;                    // stage 1: one pole
                3'd2: lp1 <= lp1 + p;                   // stage 2: lp += f bp
                3'd3: hp1 <= y0 - lp1 - p;              //          hp = x - lp - bp / Q
                3'd4: bp1 <= bp1 + p;                   //          bp += f hp
                3'd5: lp2 <= lp2 + p;                   // stage 3
                3'd6: hp2 <= lp1 - lp2 - p;
                3'd7: bp2 <= bp2 + p;
                default: ;
            endcase
        end
    end

    // DC blocker at 500 kHz: avg += (y - avg) / 8192 (~10 Hz), out = y - avg, 16 bits
    logic signed [27:0] avg = 28'sd0;
    always_ff @(posedge clk) begin
        if (reset) begin
            avg <= 28'sd0; audio <= 16'sd0;
        end else if (tick) begin : out
            logic signed [27:0] d;
            avg <= avg + ((lp2 - avg) >>> 13);
            d = lp2 - avg;
            audio <= (d > 28'sd8388607) ? 16'sd32767 : (d < -28'sd8388608) ? -16'sd32768 : 16'(d >>> 8);
        end
    end

endmodule
