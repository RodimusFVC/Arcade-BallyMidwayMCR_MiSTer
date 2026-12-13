//============================================================================
//
//  MCR tape deck: the Journey cassette / Two Tigers 8-track played from a mounted WAV file
//  Copyright (C) 2026 Rodimus
//
//  One hps_io block slot (VDNUM 1): a WAV image, 16-bit PCM, mono (both channels) or stereo (L / R), any rate.
//
//  Sector 0 on is read in order and walked as RIFF chunks (fmt read, other chunks skipped, header may span
//  sectors); the data chunk's bytes go into a byte ring (2^AW); a sector is fetched whenever the ring has room for
//  512 more bytes. At the end of the data the read wraps to its first sector (bytes before the data are dropped):
//  an endless-loop tape.
//
//  The game's motor bit (run) moves the tape: frames are taken at the file's rate while run is set and stop where
//  they are when it clears, like the deck. Gain ramps over 1024 frames (23 ms at 44.1 kHz) on start and stop, so
//  the tape coasts through its fade.
//
//  A new mount restarts from the file start. reset = power-on only: a game reset keeps the tape.
//
//============================================================================

module mcr_tape #(
    parameter int CLK_HZ = 80_000_000,
    parameter int AW     = 13
)
(
    input                      clk,
    input                      reset,
    input                      pause,
    input                      run,

    input                      img_mounted,
    input              [63:0]  img_size,
    output             [31:0]  sd_lba,
    output                     sd_rd,
    input                      sd_ack,
    input               [8:0]  sd_buff_addr,
    input               [7:0]  sd_buff_dout,
    input                      sd_buff_wr,

    output logic signed [15:0] out_l,
    output logic signed [15:0] out_r
);

logic        ok, stereo, avail, busy, pop;
logic [31:0] rate;
logic signed [15:0] sl, sr;

mcr_tape_slot #(.AW(AW)) slot
(
    .clk(clk), .reset(reset),
    .mounted(img_mounted), .img_size(img_size),
    .sd_lba(sd_lba), .sd_rd(sd_rd), .sd_ack(sd_ack),
    .sd_buff_addr(sd_buff_addr), .sd_buff_dout(sd_buff_dout), .sd_buff_wr(sd_buff_wr),
    .ok(ok), .stereo(stereo), .rate(rate), .avail(avail), .pop(pop), .busy(busy),
    .l(sl), .r(sr)
);

logic [31:0] acc;
logic        tick;
logic  [9:0] gain;

always_ff @(posedge clk) begin
    tick <= 1'b0;
    if (reset || !ok) acc <= 32'd0;
    else if (!pause) begin
        if (acc + rate >= 32'(CLK_HZ)) begin acc <= acc + rate - 32'(CLK_HZ); tick <= 1'b1; end
        else acc <= acc + rate;
    end
end

assign pop = tick & (run | (gain != 10'd0)) & avail & ~busy;

always_ff @(posedge clk) begin
    if (reset) gain <= 10'd0;
    else if (tick) begin
        if (run && gain != 10'h3FF)       gain <= gain + 10'd1;
        else if (!run && gain != 10'd0)   gain <= gain - 10'd1;
    end
end

wire signed [26:0] ml = sl * $signed({1'b0, gain});
wire signed [26:0] mr = sr * $signed({1'b0, gain});

always_ff @(posedge clk) begin
    out_l <= ok ? 16'(ml >>> 10) : 16'sd0;
    out_r <= ok ? 16'(mr >>> 10) : 16'sd0;
end

endmodule


module mcr_tape_slot #(
    parameter int AW = 13
)
(
    input                      clk,
    input                      reset,
    input                      mounted,
    input              [63:0]  img_size,

    output logic       [31:0]  sd_lba,
    output logic               sd_rd,
    input                      sd_ack,
    input               [8:0]  sd_buff_addr,
    input               [7:0]  sd_buff_dout,
    input                      sd_buff_wr,

    output logic               ok,
    output logic               stereo,
    output logic       [31:0]  rate,
    output logic               avail,
    input                      pop,
    output logic               busy,
    output logic signed [15:0] l,
    output logic signed [15:0] r
);

localparam logic [31:0] ID_FMT  = 32'h20746D66;   // "fmt " little-endian
localparam logic [31:0] ID_DATA = 32'h61746164;   // "data"
localparam logic [31:0] ID_RIFF = 32'h46464952;   // "RIFF"
localparam logic [31:0] ID_WAVE = 32'h45564157;   // "WAVE"
localparam logic [AW:0] DEPTH   = (AW+1)'(1 << AW);

typedef enum logic [1:0] { M_HDR, M_DATA, M_FAIL } mode_t;
typedef enum logic [1:0] { Q_IDLE, Q_REQ, Q_XFER } req_t;

mode_t       mode;
req_t        rq;
logic        present;
logic [31:0] size32, nxt, fmt_at, cid, csz, riff0, riff2, d_start, d_end;
logic [15:0] f_tag, f_ch, f_bits;

wire  [31:0] abs   = {sd_lba[22:0], sd_buff_addr};
wire         bw    = sd_buff_wr & sd_ack;
wire  [31:0] koff  = abs - nxt;
wire  [31:0] foff  = abs - fmt_at;
wire  [31:0] szf   = {sd_buff_dout, csz[23:0]};
wire         fmtok = (f_tag == 16'd1 || f_tag == 16'hFFFE) && f_bits == 16'd16 && (f_ch == 16'd1 || f_ch == 16'd2);
wire  [31:0] dbeg  = nxt + 32'd8;
wire  [31:0] room  = size32 - dbeg;
wire  [31:0] dlen0 = (szf < room) ? szf : room;
wire  [31:0] dlen  = dlen0 & ((f_ch == 16'd2) ? ~32'd3 : ~32'd1);
wire  [31:0] nlba  = sd_lba + 32'd1;

logic [AW-1:0] wptr, rptr, ra;
logic [AW:0]   count;
logic          push;
logic  [2:0]   rc;
logic  [7:0]   b0, b1, b2;
wire   [7:0]   q;
wire   [2:0]   nb    = stereo ? 3'd4 : 3'd2;
wire   [AW:0]  freeb = DEPTH - count;
wire           done  = busy && rc == nb;

assign push  = bw && mode == M_DATA && abs >= d_start && abs < d_end;
assign avail = mode == M_DATA && count >= (AW+1)'(nb);

dpram_dc #(.widthad_a(AW), .width_a(8)) ring
(
    .clock_a(clk), .address_a(wptr), .data_a(sd_buff_dout), .wren_a(push),
    .clock_b(clk), .address_b(ra),   .q_b(q)
);

always_ff @(posedge clk) begin
    if (reset) begin
        present <= 1'b0; ok <= 1'b0; mode <= M_FAIL; rq <= Q_IDLE; sd_rd <= 1'b0; sd_lba <= 32'd0;
        wptr <= '0; rptr <= '0; count <= '0; busy <= 1'b0;
    end else if (mounted) begin
        present <= img_size != 64'd0;
        size32  <= (img_size[63:32] != 32'd0) ? 32'hFFFFFFFF : img_size[31:0];
        ok <= 1'b0; mode <= M_HDR; rq <= Q_IDLE; sd_rd <= 1'b0; sd_lba <= 32'd0;
        nxt <= 32'd12; fmt_at <= 32'hFFFFFFF0; f_tag <= 16'd0; f_ch <= 16'd0; f_bits <= 16'd0; rate <= 32'd0;
        wptr <= '0; rptr <= '0; count <= '0; busy <= 1'b0;
    end else begin
        // sector requests: one 512-byte block at a time, only when the ring can take all of it
        case (rq)
            Q_IDLE: if (present && mode != M_FAIL && freeb >= (AW+1)'(512)) begin
                        if (mode == M_HDR && {sd_lba[22:0], 9'd0} >= size32) mode <= M_FAIL;
                        else begin sd_rd <= 1'b1; rq <= Q_REQ; end
                    end
            Q_REQ:  if (sd_ack) begin sd_rd <= 1'b0; rq <= Q_XFER; end
            Q_XFER: if (!sd_ack) begin
                        rq <= Q_IDLE;
                        if (mode == M_DATA && {nlba[22:0], 9'd0} >= d_end) sd_lba <= {9'd0, d_start[31:9]};
                        else sd_lba <= nlba;
                    end
            default: rq <= Q_IDLE;
        endcase

        // header: RIFF / WAVE check, then chunk headers from byte 12 on
        if (bw && mode == M_HDR) begin
            if (abs < 32'd4)                      riff0[8*abs[1:0] +: 8] <= sd_buff_dout;
            if (abs >= 32'd8 && abs < 32'd12)     riff2[8*abs[1:0] +: 8] <= sd_buff_dout;
            if (abs == 32'd11 && (riff0 != ID_RIFF || {sd_buff_dout, riff2[23:0]} != ID_WAVE)) mode <= M_FAIL;
            if (abs >= nxt && koff < 32'd8) begin
                if (koff < 32'd4) cid[8*koff[1:0] +: 8] <= sd_buff_dout;
                else              csz[8*koff[1:0] +: 8] <= sd_buff_dout;
                if (koff == 32'd7) begin
                    if (cid == ID_DATA) begin
                        if (fmtok && dlen != 32'd0) begin
                            mode <= M_DATA; ok <= 1'b1; stereo <= f_ch == 16'd2;
                            d_start <= dbeg; d_end <= dbeg + dlen;
                        end else mode <= M_FAIL;
                    end else begin
                        if (cid == ID_FMT) fmt_at <= dbeg;
                        nxt <= dbeg + szf + {31'd0, szf[0]};
                    end
                end
            end
            if (abs >= fmt_at && foff < 32'd16) begin
                case (foff[3:0])
                    4'd0:  f_tag[7:0]   <= sd_buff_dout;
                    4'd1:  f_tag[15:8]  <= sd_buff_dout;
                    4'd2:  f_ch[7:0]    <= sd_buff_dout;
                    4'd3:  f_ch[15:8]   <= sd_buff_dout;
                    4'd4:  rate[7:0]    <= sd_buff_dout;
                    4'd5:  rate[15:8]   <= sd_buff_dout;
                    4'd6:  rate[23:16]  <= sd_buff_dout;
                    4'd7:  rate[31:24]  <= sd_buff_dout;
                    4'd14: f_bits[7:0]  <= sd_buff_dout;
                    4'd15: f_bits[15:8] <= sd_buff_dout;
                    default: ;
                endcase
            end
        end

        // frame read: nb bytes from rptr, RAM output one clock after its address
        if (pop && avail && !busy) begin busy <= 1'b1; rc <= 3'd0; ra <= rptr; end
        else if (busy) begin
            rc <= rc + 3'd1;
            ra <= ra + 1'd1;
            case (rc)
                3'd1: b0 <= q;
                3'd2: b1 <= q;
                3'd3: b2 <= q;
                default: ;
            endcase
            if (done) begin
                busy <= 1'b0;
                rptr <= rptr + AW'(nb);
                if (stereo) begin l <= $signed({b1, b0}); r <= $signed({q, b2}); end
                else        begin l <= $signed({q, b0});  r <= $signed({q, b0}); end
            end
        end

        if (push) wptr <= wptr + 1'd1;
        count <= count + (AW+1)'(push) - (done ? (AW+1)'(nb) : '0);
    end
end

endmodule
