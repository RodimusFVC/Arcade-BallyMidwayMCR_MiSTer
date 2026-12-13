//============================================================================
//
//  MCR CPU board: Z80 bus decode, RAMs, Z80 CTC, watchdog, raster timing, background tiles, palette
//  Copyright (C) 2026 Rodimus
//
//  Boards: 90009 (MCR I), 90010 Super CPU (MCR II) and 91490 (MCR III, no schematic). 91475 comes later.
//  Facts: Claude/mcr_schematic_facts.md (Part A = 90010 schematic).
//  Based on MAME bally/mcr.cpp, mcr_v.cpp, cpu/z80/z80.cpp (Aaron Giles, Juergen Buchmueller, BSD-3-Clause)
//
//  90010 memory (schematic SEL0-5):
//    0000-BFFF ROM (rom0, shared)          C000-C7FF battery RAM, mirrored to DFFF
//    E000-E1FF sprite RAM, mirrored over E000-E7FF / F000-F7FF (A11 = 0)
//    E800-EFFF video RAM, mirrored at F800 (A11 = 1); writes to its top 128 bytes also set the 64 x 9 palette
//      (entry = offset[6:1], bit 8 = A0)
//  90009 memory (schematic p19-20): 0000-6FFF ROM, 7000-77FF battery RAM (mirror 7800),
//    F000-F1FF sprite RAM (mirror F200), F400-F7FF palette low byte {B, G}, F800-FBFF palette high byte {-, R}
//    (32 x 12 bits, write only, entry = A[4:0]), FC00-FFFF video RAM (1 byte per tile). Draw Poker: 8000-81FF RAM.
//  91490 memory: 0000-DFFF ROM, E000-E7FF battery RAM, E800-E9FF sprite RAM (mirror EA00),
//    F000-F7FF video RAM, F800-FFFF palette (write only, entry = A[6:1], bit 8 = A0). Unmapped reads FF.
//  I/O (low 8 bits, both boards): 00-04 read SSIO input ports IP0-IP4 (mirror 18), 07 read SSIO status, 00-03 write output
//    port 0 (D6 = cocktail flip, D0-D2 coin meters), 04-07 output port 4, 1C-1F SSIO command latches,
//    E0 watchdog clear, F0-F3 CTC. Unmapped reads FF.
//  Interrupts: CTC only (IM2 daisy, one device). TRG1 = ZC/TO0, TRG2 = VBLANK (each field),
//    TRG3 = "493" (once per frame). Watchdog: 16 x "493" without an E0 write resets the Z80 and CTC.
//
//============================================================================

module mcr_cpu
(
    input             clk,
    input             reset,
    input             pause,
    input             ce_cpu,         // 2.5 MHz (90010), 5 MHz (91490)
    input       [1:0] board,          // cfg byte 148: 0 = 90009, 1 = 90010, 3 = 91490
    input             dpoker,         // cfg byte 151 = 3: Draw Poker meter RAM at 8000-81FF
    input             twotiger,       // cfg byte 151 = 5: Two Tigers video RAM address swizzle
    input             spr_91464,      // cfg byte 149: sprite colour from the sprite board, not the tile
    input             bg32k,          // cfg byte 152 [3]: background ROM 32K (91490: 10-bit tile codes)
    input             ce_pix,         // 10 MHz, the last clock of each pixel slot
    input       [2:0] pix_phase,      // 0-7 within the pixel slot (ce_pix = 7)

    // the shared main Z80 (dispatcher pool slot z80_0)
    output chip_pool_pkg::z80r_i_t z80_0_i,
    input  chip_pool_pkg::z80r_o_t z80_0_o,
    output chip_pool_pkg::z80ctc_i_t ctc_0_i,   // the shared Z80 CTC (pool slot ctc_0)
    input  chip_pool_pkg::z80ctc_o_t ctc_0_o,

    // shared ROM blocks: rom0 = main program, rom1 = background tiles (port B + second read port A)
    output     [15:0] rom0_a,
    input       [7:0] rom0_d,
    output reg [14:0] rom1_a,
    input       [7:0] rom1_d,
    output reg [14:0] rom1b_a,
    input       [7:0] rom1b_d,

    // SSIO side of the bus (inputs, status, latches, output ports)
    input       [7:0] ip0, ip1, ip2, ip3, ip4,
    input       [7:0] ssio_status,
    input       [7:0] p24, p2c,       // Draw Poker: extra input ports 24 / 2C (28 reads FF)
    output reg  [7:0] dp_out,         // Draw Poker: output port 34 (D6 hopper)
    output reg [31:0] ssio_cmd,       // command latches 1C-1F, latch n = [8n+7:8n]
    output reg  [7:0] op0,
    output reg  [7:0] op4,

    // battery RAM <-> MRA NVRAM (index 4)
    input      [10:0] nv_addr,
    input       [7:0] nv_din,
    input             nv_we,
    output      [7:0] nv_dout,

    input             crt_flip,
    input             mirror_x,       // cfg byte 1 [1]: picture mirrored left-right (orientation flip X)
    input             mirror_y,       // cfg byte 1 [2]: picture mirrored top-bottom
    input       [3:0] h_adj,
    input       [3:0] v_adj,

    // sprite board: raster position, sprite RAM read port, sprite pixel back
    output      [9:0] ras_h,
    output      [7:0] ras_line,
    output            ras_field,
    input       [8:0] spr_ra,
    output      [7:0] spr_rd,
    input       [7:0] spix,           // 91399: {0, VID3-0}; 91464: {COL3-0, VID3-0}
    output ram_pool_pkg::pram_i_t [4:0] pr_i,    // RAM pool 0-4: palette low / high, battery RAM, sprite RAM, video RAM
    input  ram_pool_pkg::pram_o_t [4:0] pr_o,

    output reg  [7:0] video_r,
    output reg  [7:0] video_g,
    output reg  [7:0] video_b,
    output            video_hs,
    output            video_vs,
    output reg        video_hblank,
    output reg        video_vblank,
    output            video_field,

    output            wd_reset
);

    // ------------------------------------------------------------ raster
    wire [9:0] h;
    wire [7:0] line;
    wire       field, hblank, vblank, v493;
    mcr_timing timing
    (
        .clk(clk), .reset(reset), .ce_pix(ce_pix), .h_adj(h_adj), .v_adj(v_adj),
        .h(h), .line(line), .field(field), .hblank(hblank), .vblank(vblank),
        .hs(video_hs), .vs(video_vs), .v493(v493)
    );
    assign video_field = field;
    assign ras_h = h; assign ras_line = line; assign ras_field = field;

    // ------------------------------------------------------------ watchdog
    reg  [3:0] wd_cnt;
    reg  [5:0] wd_pulse;
    reg        v493_d;
    wire       wd_clear;
    always @(posedge clk) begin
        if (reset) begin
            wd_cnt <= 4'd0; wd_pulse <= 6'd0; v493_d <= 1'b0;
        end else begin
            v493_d <= v493;
            if (wd_pulse != 6'd0) wd_pulse <= wd_pulse - 6'd1;
            if (wd_clear)
                wd_cnt <= 4'd0;
            else if (v493 && !v493_d && !pause) begin       // frozen while paused
                if (wd_cnt == 4'd15) begin
                    wd_cnt <= 4'd0; wd_pulse <= 6'd63;
                end else
                    wd_cnt <= wd_cnt + 4'd1;
            end
        end
    end
    assign wd_reset = (wd_pulse != 6'd0);
    wire cpu_reset = reset | wd_reset;                     // the watchdog resets the Z80 and CTC, never itself

    // ------------------------------------------------------------ Z80 bus
    wire [15:0] A    = z80_0_o.a;
    wire  [7:0] dout = z80_0_o.dout;
    wire        m1   = ~z80_0_o.m1_n;
    wire        mreq = ~z80_0_o.mreq_n;
    wire        iorq = ~z80_0_o.iorq_n;
    wire        rd   = ~z80_0_o.rd_n;
    wire        wr   = ~z80_0_o.wr_n;
    wire        rfsh = ~z80_0_o.rfsh_n;

    wire mem_rd = mreq && rd && !rfsh;
    wire mem_wr = mreq && wr && !cpu_reset;
    wire io_rd  = iorq && rd && !m1;
    wire io_wr  = iorq && wr && !m1 && !cpu_reset;
    wire inta_l = iorq && m1;
    wire fetch  = m1 && mreq && rd && !rfsh;

    wire mcr1    = (board == 2'd0);
    wire mcr3    = (board == 2'd3);
    reg  cs_rom, cs_nv, cs_spr, cs_vram, cs_pal;
    always @(*) begin
        case (board)
            2'd0: begin                                                          // 90009
                cs_rom  = (A[15:12] < 4'h7);                                     // 0000-6FFF
                cs_nv   = (A[15:12] == 4'h7);                                    // 7000-7FFF
                cs_spr  = (A[15:10] == 6'b111100);                               // F000-F3FF
                cs_vram = (A[15:10] == 6'b111111);                               // FC00-FFFF
                cs_pal  = 1'b0;                                                  // F400-FBFF: pal1 below
            end
            2'd3: begin                                                          // 91490
                cs_rom  = (A[15:13] != 3'b111);                                  // 0000-DFFF
                cs_nv   = (A[15:11] == 5'b11100);                                // E000-E7FF
                cs_spr  = (A[15:10] == 6'b111010);                               // E800-EBFF
                cs_vram = (A[15:11] == 5'b11110);                                // F000-F7FF
                cs_pal  = (A[15:11] == 5'b11111);                                // F800-FFFF
            end
            default: begin                                                       // 90010
                cs_rom  = (A[15:14] != 2'b11);                                   // 0000-BFFF
                cs_nv   = (A[15:13] == 3'b110);                                  // C000-DFFF
                cs_spr  = (A[15:13] == 3'b111) && !A[11];
                cs_vram = (A[15:13] == 3'b111) &&  A[11];
                cs_pal  = (A[15:13] == 3'b111) &&  A[11] && (twotiger ? (A[9:6] == 4'hF) : (A[10:7] == 4'hF));
            end
        endcase
    end
    wire cs_pal1l = mcr1 && (A[15:10] == 6'b111101);                             // 90009 F400-F7FF
    wire cs_pal1h = mcr1 && (A[15:10] == 6'b111110);                             // 90009 F800-FBFF
    wire cs_meter = mcr1 && dpoker && (A[15:9] == 7'b1000000);                   // Draw Poker 8000-81FF

    // end-of-cycle strobes (from the LaserdiscGames LD-V1000 firmware board)
    reg  [7:0] ba_q, bd_q;
    reg        iw_q, ia_q, f_q, last_ed;
    reg  [7:0] fop_q;
    wire [7:0] cpu_di;
    always @(posedge clk) begin
        if (io_wr) begin ba_q <= A[7:0]; bd_q <= dout; end
        if (fetch) fop_q <= cpu_di;
        iw_q <= io_wr; ia_q <= inta_l; f_q <= fetch;
    end
    wire io_wr_end = iw_q && !io_wr;
    wire inta_stb  = inta_l && !ia_q;
    wire fetch_end = f_q && !fetch;
    wire reti_stb  = fetch_end && last_ed && (fop_q == 8'h4D);
    always @(posedge clk) begin
        if (cpu_reset)      last_ed <= 1'b0;
        else if (fetch_end) last_ed <= (fop_q == 8'hED);
    end

    wire io_ssio = (A[7:5] == 3'b000);
    assign wd_clear = io_wr && (A[7:0] == 8'hE0);
    wire ctc_we  = io_wr_end && (ba_q[7:2] == 6'b111100);

    always @(posedge clk) begin
        if (reset) begin
            op0 <= 8'h00; op4 <= 8'h00; dp_out <= 8'h00;
            ssio_cmd <= 32'd0;
        end else if (io_wr) begin
            if (A[7:0] <= 8'h03) op0 <= dout;
            if (A[7:2] == 6'b000001) op4 <= dout;
            if (A[7:2] == 6'b000111) ssio_cmd[{A[1:0], 3'b000} +: 8] <= dout;
            if (dpoker && A[7:0] == 8'h34) dp_out <= dout;
        end
    end

    // ------------------------------------------------------------ RAMs
    // battery RAM is stored inverted on both ports, so an unloaded (zeroed) block reads FF, like an nvram
    // DEFAULT_ALL_1. On all-zero RAM Solar Fox builds garbage tables (wrong coin screen, sprites written over the
    // palette, crash on coin); .nvm files keep the true byte values.
    wire [7:0] nv_q, spr_q, vram_q, nv_qi, nv_douti;
    // pool 2: battery RAM (port A CPU, port B .nvm load / save)
    assign pr_i[2].a_addr = 16'(A[10:0]);
    assign pr_i[2].a_d    = ~dout;
    assign pr_i[2].a_we   = mem_wr && cs_nv;
    assign pr_i[2].b_addr = 16'(nv_addr);
    assign pr_i[2].b_d    = ~nv_din;
    assign pr_i[2].b_we   = nv_we;
    assign nv_qi    = pr_o[2].a_q;
    assign nv_douti = pr_o[2].b_q;
    assign nv_q    = ~nv_qi;
    assign nv_dout = ~nv_douti;
    // pool 3: sprite RAM (port A CPU, port B the sprite board)
    assign pr_i[3].a_addr = 16'(A[8:0]);
    assign pr_i[3].a_d    = dout;
    assign pr_i[3].a_we   = mem_wr && cs_spr;
    assign pr_i[3].b_addr = 16'(spr_ra);
    assign pr_i[3].b_d    = 8'h00;
    assign pr_i[3].b_we   = 1'b0;
    assign spr_q  = pr_o[3].a_q;
    assign spr_rd = pr_o[3].b_q;
    reg  [10:0] vaddr;
    wire  [7:0] vq;
    // Two Tigers: the CPU's A10 is the RAM's A0, A9-A0 its A10-A1.
    // Draw Poker's meter RAM (8000-81FF) uses 000-1FF: the 90009 tiles sit at 400-7FF (FC00 = A10 set).
    wire [10:0] vram_a = cs_meter ? {2'b00, A[8:0]} : twotiger ? {A[9:0], A[10]} : A[10:0];
    // pool 4: video RAM (port A CPU, port B the tile fetch)
    assign pr_i[4].a_addr = 16'(vram_a);
    assign pr_i[4].a_d    = dout;
    assign pr_i[4].a_we   = mem_wr && (cs_vram || cs_meter);
    assign pr_i[4].b_addr = 16'(vaddr);
    assign pr_i[4].b_d    = 8'h00;
    assign pr_i[4].b_we   = 1'b0;
    assign vram_q = pr_o[4].a_q;
    assign vq     = pr_o[4].b_q;

    // palette, one store for every CPU board: pal_l = data byte, pal_h = the rest
    //   90010 / 91490: 64 x 9 (93419), pal_h[0] = A0; 90010 writes through the top 128 bytes of video RAM, 91490 at
    //     F800-FFFF, Two Tigers (A10 / A0 swap above)
    //   90009: 32 x 12 (7489 x 6), 4 bits per gun (xRBG 444): pal_l = {B, G} (F400), pal_h = R (F800)
    wire [5:0] pal_wa = mcr1 ? {1'b0, A[4:0]} : twotiger ? {A[10], A[5:1]} : A[6:1];
    assign pr_i[0].a_addr = 16'(pal_wa);
    assign pr_i[0].a_d    = dout;
    assign pr_i[0].a_we   = mem_wr && (cs_pal || cs_pal1l);
    assign pr_i[1].a_addr = 16'(pal_wa);
    assign pr_i[1].a_d    = {4'b0000, mcr1 ? dout[3:0] : {3'b000, A[0]}};
    assign pr_i[1].a_we   = mem_wr && (cs_pal || cs_pal1h);

    assign rom0_a = A;

    // ------------------------------------------------------------ CTC
    wire [7:0] ctc_do, ctc_vec;
    wire [3:0] ctc_zc;
    wire       ctc_int_n;
    assign ctc_0_i.reset_n = ~cpu_reset;
    assign ctc_0_i.ce      = ce_cpu & ~pause;
    assign ctc_0_i.wr_stb  = ctc_we;
    assign ctc_0_i.wsel    = ba_q[1:0];
    assign ctc_0_i.wdata   = bd_q;
    assign ctc_0_i.rsel    = A[1:0];
    assign ctc_0_i.trg     = {v493, vblank, ctc_zc[0], 1'b0};    // TRG3 "493", TRG2 VBLANK, TRG1 = ZC/TO0
    assign ctc_0_i.trg_en  = ~pause;
    assign ctc_0_i.inta    = inta_stb;
    assign ctc_0_i.reti    = reti_stb;
    assign ctc_0_i.iei_n   = 1'b0;          // the only daisy-chain device on the main CPU: top of the chain (IEI high)
    assign ctc_do    = ctc_0_o.dout;
    assign ctc_int_n = ctc_0_o.int_n;
    assign ctc_vec   = ctc_0_o.ack_vector;
    assign ctc_zc    = ctc_0_o.zc_to;

    // ------------------------------------------------------------ power-on register state
    // A Z80 powers up with IX = IY = FFFF (real Z80); the T80 register file starts at 0. Tapper / Timber push
    // IX or IY as a cold-start check and take the warm path on 0000 (halt with no CTC set up -> watchdog). After a
    // core reset (not a watchdog reset, which keeps the registers) the first fetches are fed
    // LD IX,FFFF / LD IY,FFFF / JP 0000 (addresses 0000-000A), then the ROM runs from 0000.
    reg        boot, rd_a_q;
    reg  [7:0] boot_d;
    wire       rd_a = mem_rd && (A == 16'h000A);
    always @(posedge clk) begin
        rd_a_q <= rd_a;
        if (reset)               boot <= 1'b1;
        else if (rd_a_q && !rd_a) boot <= 1'b0;            // the JP's last operand read has ended
    end
    always @(*) begin
        case (A[3:0])
            4'h0: boot_d = 8'hDD;  4'h1: boot_d = 8'h21;  4'h2: boot_d = 8'hFF;  4'h3: boot_d = 8'hFF;
            4'h4: boot_d = 8'hFD;  4'h5: boot_d = 8'h21;  4'h6: boot_d = 8'hFF;  4'h7: boot_d = 8'hFF;
            4'h8: boot_d = 8'hC3;  4'h9: boot_d = 8'h00;  default: boot_d = 8'h00;
        endcase
    end

    // ------------------------------------------------------------ CPU data in
    reg [7:0] di;
    always @(*) begin
        di = 8'hFF;
        if (inta_l)
            di = ctc_vec;
        else if (mem_rd) begin
            if (boot)         di = boot_d;
            else if (cs_rom)  di = rom0_d;
            else if (cs_nv)   di = nv_q;
            else if (cs_spr)  di = spr_q;
            else if (cs_vram) di = vram_q;
            else if (cs_meter) di = vram_q;
        end else if (io_rd) begin
            if (io_ssio) begin
                case (A[2:0])
                    3'd0: di = ip0;
                    3'd1: di = ip1;
                    3'd2: di = ip2;
                    3'd3: di = ip3;
                    3'd4: di = ip4;
                    3'd7: di = ssio_status;
                    default: di = 8'hFF;
                endcase
            end else if (A[7:2] == 6'b111100)
                di = ctc_do;
            else if (dpoker && A[7:0] == 8'h24)
                di = p24;
            else if (dpoker && A[7:0] == 8'h2C)
                di = p2c;
        end
    end
    assign cpu_di = di;

    assign z80_0_i.reset_n = ~cpu_reset;
    assign z80_0_i.ce      = ce_cpu & ~pause;
    assign z80_0_i.wait_n  = 1'b1;
    assign z80_0_i.int_n   = ctc_int_n;
    assign z80_0_i.nmi_n   = 1'b1;
    assign z80_0_i.di      = di;

    // ------------------------------------------------------------ background (90009, 90010, 91490)
    // 90009 (mcr_90009_get_tile_info): 1 byte per tile = code, no flips, colour 0, sprite colour base 0x10;
    // 4K ROM halves.
    // 32 x 30 tiles, 2 bytes each (90010): code = [8:0], H flip [9], V flip [10],
    // colour [12:11], sprite colour bank [15:14]. 91490 (mcr_91490_get_tile_info): code = [9:0], H flip [10],
    // V flip [11], colour [13:12], [15:14] unused (the 91464 colours its sprites). Tiles are 8 x 8 drawn 2 x 2
    // (16 x 16 on screen); 4 bpp from two ROM halves, 2 bits each (planes 3-2 = high half,
    // 1-0 = low half, MSB first). Halves of 8K (code mod 512), or 16K with a 32K ROM (code mod 1024).
    // One pixel per 8-clock slot: video RAM low / high byte, then both ROM halves at once (rom1 ports B and A).
    wire       flip = op0[6] ^ crt_flip;
    wire [8:0] sx = (flip ^ mirror_x) ? ~h[8:0] : h[8:0];
    wire [8:0] vy = {line, field};
    wire [8:0] sy = (flip ^ mirror_y) ? (9'd479 - vy) : vy;

    reg  [7:0] lo;
    reg  [1:0] col_grp, spr_bank;
    reg  [1:0] pxk;
    always @(posedge clk) begin
        case (pix_phase)
            3'd0: vaddr <= mcr1 ? {1'b1, sy[8:4], sx[8:4]} : {sy[8:4], sx[8:4], 1'b0};   // 90009: FC00 = A10 set
            3'd2: begin lo <= vq; if (!mcr1) vaddr[0] <= 1'b1; end
            3'd4: begin : tile
                reg [2:0] px, py;
                reg [9:0] code;
                px   = sx[3:1] ^ {3{mcr3 ? vq[2] : mcr1 ? 1'b0 : vq[1]}};
                py   = sy[3:1] ^ {3{mcr3 ? vq[3] : mcr1 ? 1'b0 : vq[2]}};
                code = mcr3 ? {vq[1:0], lo} : mcr1 ? {2'b00, vq} : {1'b0, vq[0], lo};
                if (mcr1) begin
                    rom1_a  <= {3'b000, code[7:0], py, px[2]};  // low half (gfx1 0000-0FFF)
                    rom1b_a <= {3'b001, code[7:0], py, px[2]};  // high half (gfx1 1000-1FFF)
                end else if (mcr3 && bg32k) begin
                    rom1_a  <= {1'b0, code, py, px[2]};     // low half (gfx1 0000-3FFF)
                    rom1b_a <= {1'b1, code, py, px[2]};     // high half (gfx1 4000-7FFF)
                end else begin
                    rom1_a  <= {2'b00, code[8:0], py, px[2]};   // low half (gfx1 0000-1FFF)
                    rom1b_a <= {2'b01, code[8:0], py, px[2]};   // high half (gfx1 2000-3FFF)
                end
                col_grp <= mcr3 ? vq[5:4] : mcr1 ? 2'b00 : vq[4:3];
                spr_bank <= mcr1 ? 2'b01 : vq[7:6];
                pxk     <= px[1:0];
            end
            default: ;
        endcase
    end

    // pixel value at phase 6, out with the slot's end (one slot behind the counters, as hs / vs).
    // A sprite pixel wins where its low 3 bits are not 0, in the sprite bank of the tile under it (Part A),
    // or in the 91464's colour group (91464 with the 91490: colour = COL1-0).
    wire [2:0] bit_hi = 3'd7 - {pxk, 1'b0};
    wire [3:0] pix = {rom1b_d[bit_hi], rom1b_d[bit_hi - 3'd1], rom1_d[bit_hi], rom1_d[bit_hi - 3'd1]};
    wire [1:0] sbank = spr_91464 ? spix[5:4] : spr_bank;
    wire [5:0] pidx = (spix[2:0] != 3'd0) ? {sbank, spix[3:0]} : {col_grp, pix};
    assign pr_i[0].b_addr = 16'(pidx);
    assign pr_i[0].b_d    = 8'h00;
    assign pr_i[0].b_we   = 1'b0;
    assign pr_i[1].b_addr = 16'(pidx);
    assign pr_i[1].b_d    = 8'h00;
    assign pr_i[1].b_we   = 1'b0;
    wire [11:0] pcol1 = {pr_o[1].b_q[3:0], pr_o[0].b_q};    // 90009 {R, B, G}; others: [8:0] = 9-bit entry
    wire  [8:0] pcol  = pcol1[8:0];
    // 91475 (Journey): each gun is c << 5 | c << 1, and a sprite pixel on an odd entry of colour group 3 (the
    // sprite half of the palette) also gets the low bit of each nibble: the board's extra grey steps.
    // Registered with the palette address, so it lines up with the clocked colour read.
    wire j475 = (board == 2'd2);
    reg  grey1;
    always @(posedge clk) grey1 <= (spix[2:0] != 3'd0) && (pidx[5:4] == 2'b11) && pidx[0];
    // the pool palette is a clocked read: the index set up at phase 6 gives its colour at phase 7 = ce_pix

    always @(posedge clk) begin
        if (ce_pix) begin
            video_hblank <= hblank;
            video_vblank <= vblank;
            if (hblank || vblank) begin
                video_r <= 8'd0; video_g <= 8'd0; video_b <= 8'd0;
            end else if (mcr1) begin                        // 4-bit guns -> 8 bits (nibble repeated)
                video_r <= {2{pcol1[11:8]}}; video_g <= {2{pcol1[3:0]}}; video_b <= {2{pcol1[7:4]}};
            end else if (j475) begin
                video_r <= {pcol[8:6], grey1, pcol[8:6], grey1};
                video_g <= {pcol[2:0], grey1, pcol[2:0], grey1};
                video_b <= {pcol[5:3], grey1, pcol[5:3], grey1};
            end else begin                                  // 3-bit resistor ladder -> 8 bits (bits repeated)
                video_r <= {pcol[8:6], pcol[8:6], pcol[8:7]};
                video_g <= {pcol[2:0], pcol[2:0], pcol[2:1]};
                video_b <= {pcol[5:3], pcol[5:3], pcol[5:4]};
            end
        end
    end

endmodule
