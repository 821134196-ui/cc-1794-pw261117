// -----------------------------------------------------------------------------
// rle_decoder.v
//
// Synthesizable run-length decoder for a display line.
//
//   * Input  : stream of (color, len) segments, valid/ready handshake.
//              len == 0 segments are swallowed at the accept edge: they occupy
//              no storage, emit no pixel and never block the stream.
//   * Output : one pixel per clock while a line is active, valid/ready
//              handshake (pix_ready may stall; color is held stable then).
//   * Lines  : a line_start pulse begins a line; the decoder emits exactly
//              PIX_PER_LINE pixels, pulses line_done and waits for the next
//              line_start (re-synchronization point). line_start is ignored
//              while a line is active.
//   * Overrun: when a segment is promoted to "current", its length is checked
//              against the pixels remaining in the line. If len > remaining
//              (e.g. 2 pixels left but the run demands 3), err_overflow pulses,
//              the current line is aborted immediately and the offending
//              segment is discarded wholesale -- no residual color is emitted,
//              neither for this line nor the next. The next line_start starts
//              a clean line.
//   * Storage: exactly two segment slots -- the current run and one waiting
//              run. Nothing else is buffered.
//   * No latches: a single clocked process plus pure continuous assignments.
// -----------------------------------------------------------------------------
`default_nettype none

module rle_decoder #(
    parameter COLOR_W      = 8,    // pixel color width
    parameter LEN_W        = 10,   // run-length width; must be able to express
                                   // values > PIX_PER_LINE so overruns are seen
    parameter PIX_PER_LINE = 640   // pixels per display line
) (
    input  wire               clk,
    input  wire               rst,          // synchronous, active high

    // segment input stream
    input  wire               seg_valid,
    output wire               seg_ready,
    input  wire [COLOR_W-1:0] seg_color,
    input  wire [LEN_W-1:0]   seg_len,

    // pixel output stream
    output wire               pix_valid,
    input  wire               pix_ready,
    output wire [COLOR_W-1:0] pix_color,

    // line control / status
    input  wire               line_start,   // 1-cycle pulse, ignored if active
    output wire               line_active,
    output reg                line_done,    // 1-cycle pulse: line filled exactly
    output reg                err_overflow  // 1-cycle pulse: run overran, aborted
);

    // counts 0..PIX_PER_LINE (x_cnt+1 must also fit)
    localparam XW = (PIX_PER_LINE <= 1) ? 1 : $clog2(PIX_PER_LINE + 1);

    localparam [XW-1:0] LINE_C  = PIX_PER_LINE;     // implicit truncation is
    localparam [XW-1:0] LINE_M1 = PIX_PER_LINE - 1; // safe: values fit XW bits

    // ------------------------------------------------------------------
    // Storage: current run + one waiting run. That is all.
    // ------------------------------------------------------------------
    reg               cur_valid;
    reg  [COLOR_W-1:0] cur_color;
    reg  [LEN_W-1:0]  cur_rem;     // pixels of current run not yet emitted
                                   // (invariant: 1 <= cur_rem <= room-in-line)
    reg               wait_valid;
    reg  [COLOR_W-1:0] wait_color;
    reg  [LEN_W-1:0]  wait_len;    // always >= 1 (len==0 dropped at input)

    reg               active;
    reg  [XW-1:0]     x_cnt;       // pixels emitted so far in this line

    // ------------------------------------------------------------------
    // Combinational datapath (no latches possible: assigns only)
    // ------------------------------------------------------------------
    assign line_active = active;
    assign pix_valid   = active & cur_valid;
    assign pix_color   = cur_color;

    wire            cur_fire  = pix_valid & pix_ready;        // pixel leaves now
    wire [XW-1:0]   x_next    = x_cnt + {{(XW-1){1'b0}}, cur_fire};
    wire            line_last = cur_fire & (x_cnt == LINE_M1);// completing pixel
    wire            cur_drain = ~cur_valid |
                                (cur_fire & (cur_rem == {{(LEN_W-1){1'b0}}, 1'b1}));

    // promote the waiting run to current (never on the line-completing beat)
    wire            do_move   = active & cur_drain & wait_valid & ~line_last;

    // free pixels in this line after the current beat
    wire [XW-1:0]   room      = LINE_C - x_next;

    // run demands more pixels than the line has left -> error
    // (unsigned compare; the narrower operand is zero-extended)
    wire            overrun   = do_move & (wait_len > room);

    // accept input when the waiting slot is empty or frees up this cycle
    assign seg_ready = ~wait_valid | do_move;
    wire  seg_take   = seg_valid & seg_ready;

    // ------------------------------------------------------------------
    // Sequential logic
    // ------------------------------------------------------------------
    always @(posedge clk) begin
        if (rst) begin
            cur_valid    <= 1'b0;
            cur_color    <= {COLOR_W{1'b0}};
            cur_rem      <= {LEN_W{1'b0}};
            wait_valid   <= 1'b0;
            wait_color   <= {COLOR_W{1'b0}};
            wait_len     <= {LEN_W{1'b0}};
            active       <= 1'b0;
            x_cnt        <= {XW{1'b0}};
            line_done    <= 1'b0;
            err_overflow <= 1'b0;
        end else begin
            line_done    <= 1'b0;   // pulses default low
            err_overflow <= 1'b0;

            // emit one pixel
            if (cur_fire) begin
                cur_rem <= cur_rem - 1'b1;
                x_cnt   <= x_next;
                if (cur_rem == {{(LEN_W-1){1'b0}}, 1'b1})
                    cur_valid <= 1'b0;
            end

            // line filled exactly: stop, wait for next line_start.
            // (cur_rem <= room invariant guarantees the current run drains
            //  exactly on this beat, so cur_valid must clear here.)
            if (line_last) begin
                active    <= 1'b0;
                x_cnt     <= {XW{1'b0}};
                cur_valid <= 1'b0;
                line_done <= 1'b1;
            end

            // promote waiting run, or abort the line on overrun
            if (do_move) begin
                if (overrun) begin
                    err_overflow <= 1'b1;   // report
                    active       <= 1'b0;   // stop the current line now
                    x_cnt        <= {XW{1'b0}};
                    cur_valid    <= 1'b0;
                    wait_valid   <= 1'b0;   // drop offending run: no residual
                end else begin
                    cur_valid    <= 1'b1;
                    cur_color    <= wait_color;
                    cur_rem      <= wait_len;
                    wait_valid   <= 1'b0;
                end
            end

            // fill the waiting slot; zero-length segments vanish here
            if (seg_take && (seg_len != {LEN_W{1'b0}})) begin
                wait_valid <= 1'b1;
                wait_color <= seg_color;
                wait_len   <= seg_len;
            end

            // (re)synchronize: begin a fresh line
            if (line_start && !active) begin
                active <= 1'b1;
                x_cnt  <= {XW{1'b0}};
            end
        end
    end

endmodule

`default_nettype wire
