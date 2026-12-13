//============================================================================
//
//  MCR 90-degree HDMI rotation that stays interlaced (field weave)
//  Copyright (C) 2026 Rodimus
//
//  The board draws 512 x 480 as two fields of 240 lines: field 0 = picture rows 2 * line, field 1 = rows
//  2 * line + 1. Like the turned CRT, each field draws only its own lines of the turned picture; the other lines keep
//  what the previous field drew. Static detail (sprites are drawn at full 480-line detail) stays still; what moves or
//  changes between fields keeps its field-to-field shimmer.
//
//  The frame is stored turned (ROT90 sets clockwise, ROT270 counter-clockwise), 32 bits a pixel ({0, B, G, R},
//  FB_FORMAT 00110), in four 1 MB buffers at 0x24000000. Field k writes every pixel into buffer k (which already holds
//  field k - 1's lines) and into buffer k + 1 (so it starts with field k's lines), both mod 4: at the end of field k,
//  buffer k is a complete weave of fields k - 1 and k. At its frame start the scaler takes the newest complete
//  buffer; the two being written are never the one on screen.
//
//  Two 32-bit writes per board pixel go through a 64-entry FIFO (one entry per pixel), each held while DDRAM_BUSY.
//
//============================================================================

module mcr_field_rotate
(
    input             clk,
    input             ce_pix,
    input       [7:0] r,
    input       [7:0] g,
    input       [7:0] b,
    input             hblank,
    input             vblank,
    input             vs,
    input             field,           // 0 = even picture rows, 1 = odd rows

    input             rotate_ccw,      // 1: ROT270 set, turn counter-clockwise
    input             no_rotate,       // 1: framebuffer off (horizontal set, Orientation Horz, direct video)

    output            FB_EN,
    output      [4:0] FB_FORMAT,
    output     [11:0] FB_WIDTH,
    output     [11:0] FB_HEIGHT,
    output     [31:0] FB_BASE,
    output     [13:0] FB_STRIDE,
    input             FB_VBL,

    input             DDRAM_BUSY,
    output      [7:0] DDRAM_BURSTCNT,
    output     [28:0] DDRAM_ADDR,
    output     [63:0] DDRAM_DIN,
    output      [7:0] DDRAM_BE,
    output            DDRAM_WE,
    output            DDRAM_RD
);
    wire de = ~hblank & ~vblank;

    // ---- geometry, measured every field ----
    reg  [11:0] hsz = 12'd512;                  // pixels per line = rows of the turned frame
    reg  [11:0] vsz = 12'd240;                  // lines per field; the turned frame is 2 * vsz pixels wide
    wire [13:0] stride = {vsz[10:1] + vsz[0], 4'b0000};        // bytes per turned row (8 * vsz, 16-byte multiple)
    reg  [19:0] last_row = 20'd981120;          // byte offset of the turned frame's last row

    assign FB_FORMAT = 5'b00110;
    assign FB_WIDTH  = {vsz[10:0], 1'b0};
    assign FB_HEIGHT = hsz;
    assign FB_STRIDE = stride;

    // ---- buffers: tk = the one this field completes ----
    reg  [1:0] tk = 2'd0, done = 2'd3, rbuf = 2'd3;
    reg        fresh = 1'b0;
    reg  [2:0] fb_on = 3'd0;
    reg        vbl_q = 1'b0;
    wire       vbl_rise = FB_VBL & ~vbl_q;

    assign FB_EN   = fb_on[2] & ~no_rotate;
    assign FB_BASE = 32'h2400_0000 | {10'd0, rbuf, 20'd0};

    // ---- raster ----
    reg         de_q = 1'b0, vs_q = 1'b0;
    reg  [11:0] x = 12'd0;                      // pixel within the line
    reg  [11:0] ln = 12'd0;                     // line within the field
    reg  [19:0] off;                            // next pixel's byte offset in the buffer
    wire        vs_rise   = ce_pix & vs & ~vs_q;
    wire        vs_fall   = ce_pix & ~vs & vs_q;
    wire        line_head = de & ~de_q;
    wire [12:0] col       = {ln, field};        // column of the 480-row picture
    wire [19:0] line_off  = rotate_ccw ? (last_row + {5'd0, col, 2'b00})
                                       : {5'd0, {vsz, 1'b0} - 13'd1 - col, 2'b00};
    wire [19:0] pix_off   = line_head ? line_off : off;

    // ---- FIFO: {pixel, offset[19:2], buffer} ----
    reg  [43:0] fifo [0:63];
    reg   [5:0] wp = 6'd0, rp = 6'd0;
    wire        push = ce_pix & de & ~no_rotate & ~x[9] & (wp + 6'd1 != rp);

    always @(posedge clk) begin
        if (push) fifo[wp] <= {b, g, r, pix_off[19:2], tk};
    end

    wire [1:0] rbuf_n = !vbl_rise ? rbuf : vs_rise ? tk : fresh ? done : rbuf;

    always @(posedge clk) begin
        vbl_q <= FB_VBL;
        rbuf  <= rbuf_n;
        if (vs_rise) begin
            done  <= tk;
            tk    <= tk + 2'd1;
            fresh <= ~vbl_rise;
            fb_on <= {fb_on[1:0], ~no_rotate};
        end else if (vbl_rise)
            fresh <= 1'b0;

        if (push) wp <= wp + 6'd1;

        if (ce_pix) begin
            de_q <= de;
            vs_q <= vs;
            if (de) begin
                x   <= x + 12'd1;
                off <= rotate_ccw ? (pix_off - {6'd0, stride}) : (pix_off + {6'd0, stride});
            end else
                x <= 12'd0;
            if (de_q & ~de) begin
                hsz <= x;
                ln  <= ln + 12'd1;
            end
        end
        if (vs_rise) begin
            vsz <= ln;
            ln  <= 12'd0;
        end
        if (vs_fall)
            last_row <= hsz * stride - {6'd0, stride};
    end

    // ---- DDR3: per entry, write A = buffer tk of that field, then B = the next buffer ----
    reg         wr = 1'b0, wsec = 1'b0;
    reg  [43:0] cur;
    wire        free = ~wr | ~DDRAM_BUSY;       // nothing presented, or the presented write is taken at this edge
    always @(posedge clk) begin
        if (free) begin
            if (wr && !wsec)
                wsec <= 1'b1;
            else if (wp != rp) begin
                cur  <= fifo[rp];
                rp   <= rp + 6'd1;
                wr   <= 1'b1;
                wsec <= 1'b0;
            end else
                wr <= 1'b0;
        end
    end

    wire [23:0] c_pix = cur[43:20];
    wire [17:0] c_off = cur[19:2];              // 32-bit pixel index in the buffer
    wire  [1:0] c_buf = cur[1:0] + {1'b0, wsec};
    assign DDRAM_BURSTCNT = 8'd1;
    assign DDRAM_ADDR     = 29'h0480_0000 | {10'd0, c_buf, c_off[17:1]};
    assign DDRAM_DIN      = {8'h00, c_pix, 8'h00, c_pix};
    assign DDRAM_BE       = c_off[0] ? 8'hF0 : 8'h0F;
    assign DDRAM_WE       = wr;
    assign DDRAM_RD       = 1'b0;
endmodule
