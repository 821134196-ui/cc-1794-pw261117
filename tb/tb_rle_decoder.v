// -----------------------------------------------------------------------------
// tb_rle_decoder.v -- self-checking testbench for rle_decoder
//
// Scenario groups (each reviewed as a waveform afterwards):
//   A: exact fill -- runs sum to exactly PIX_PER_LINE, 1 pixel/cycle, no bubble
//   B: stalls    -- pix_ready backpressure (output held) + input backpressure
//                   (waiting slot full) + waiting segment survives line boundary
//   C: zero-length segments -- swallowed, no pixel, no storage, no error
//   D: overrun   -- last run longer than the rest of the line: err_overflow,
//                   line aborted, residual color dropped, next line resyncs
//
// Stimulus is driven on negedge, the DUT samples on posedge: race-free.
// The scoreboard samples at negedge and predicts the transfer at the next
// posedge.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps

module tb_rle_decoder;

    localparam COLOR_W = 8;
    localparam LEN_W   = 5;
    localparam LINE    = 8;

    reg clk = 1'b0;
    always #5 clk = ~clk;

    reg                  rst;
    reg                  seg_valid;
    wire                 seg_ready;
    reg  [COLOR_W-1:0]   seg_color;
    reg  [LEN_W-1:0]     seg_len;
    wire                 pix_valid;
    reg                  pix_ready;
    wire [COLOR_W-1:0]   pix_color;
    reg                  line_start;
    wire                 line_active;
    wire                 line_done;
    wire                 err_overflow;

    rle_decoder #(
        .COLOR_W      (COLOR_W),
        .LEN_W        (LEN_W),
        .PIX_PER_LINE (LINE)
    ) dut (
        .clk          (clk),
        .rst          (rst),
        .seg_valid    (seg_valid),
        .seg_ready    (seg_ready),
        .seg_color    (seg_color),
        .seg_len      (seg_len),
        .pix_valid    (pix_valid),
        .pix_ready    (pix_ready),
        .pix_color    (pix_color),
        .line_start   (line_start),
        .line_active  (line_active),
        .line_done    (line_done),
        .err_overflow (err_overflow)
    );

    // ------------------------------------------------------------------
    // Scoreboard / monitors (all sampled at negedge)
    // ------------------------------------------------------------------
    integer cyc = 0;
    always @(posedge clk) cyc <= cyc + 1;

    reg [7:0] exp_q [0:4095];
    integer   exp_head = 0, exp_tail = 0;
    integer   err_seen = 0, done_seen = 0;
    integer   errors = 0;
    integer   pix_cnt = 0;
    integer   pix_cyc [0:4095];
    integer   bp_seen = 0;          // input backpressure observed
    reg       hold_armed = 1'b0;
    reg [7:0] hold_color = 8'h00;

    // Scoreboard samples at posedge: in the active region it sees the
    // pre-edge values, i.e. exactly the handshake state of the transfer
    // committed by this edge. Stimulus moves on negedge, so no races.
    always @(posedge clk) begin
        if (!rst) begin
            // pixel transfer predicted at the coming posedge
            if (pix_valid && pix_ready) begin
                if (exp_head == exp_tail) begin
                    $display("ERROR @cyc %0d: unexpected pixel 0x%02x", cyc, pix_color);
                    errors = errors + 1;
                end else if (pix_color !== exp_q[exp_head]) begin
                    $display("ERROR @cyc %0d: pixel 0x%02x, expected 0x%02x (idx %0d)",
                             cyc, pix_color, exp_q[exp_head], exp_head);
                    errors = errors + 1;
                    exp_head = exp_head + 1;
                end else begin
                    exp_head = exp_head + 1;
                end
                pix_cyc[pix_cnt] = cyc;
                pix_cnt = pix_cnt + 1;
            end

            // output must hold stable while stalled
            if (hold_armed) begin
                if (!(pix_valid && pix_color === hold_color)) begin
                    $display("ERROR @cyc %0d: output not held during stall", cyc);
                    errors = errors + 1;
                end
            end
            hold_armed = pix_valid && !pix_ready;
            hold_color = pix_color;

            // input backpressure observation
            if (seg_valid && !seg_ready) bp_seen = bp_seen + 1;

            // error pulse: line must be inactive and no pixel emitted
            if (err_overflow) begin
                err_seen = err_seen + 1;
                if (line_active || pix_valid) begin
                    $display("ERROR @cyc %0d: err_overflow but line still active/emitting", cyc);
                    errors = errors + 1;
                end
            end
            if (line_done) done_seen = done_seen + 1;
        end
    end

    // ------------------------------------------------------------------
    // Stimulus helpers
    // ------------------------------------------------------------------
    task push_run(input [7:0] c, input integer n);
        integer i;
        begin
            for (i = 0; i < n; i = i + 1) begin
                exp_q[exp_tail] = c;
                exp_tail = exp_tail + 1;
            end
        end
    endtask

    // Drive on negedge, but judge the handshake on posedge: seg_ready is
    // combinational and may move mid-cycle (it depends on pix_ready), so
    // only the posedge value -- the one the DUT itself samples -- counts.
    task send_seg(input [COLOR_W-1:0] color, input [LEN_W-1:0] len);
        begin
            @(negedge clk);
            seg_valid = 1'b1;
            seg_color = color;
            seg_len   = len;
            @(posedge clk);
            while (seg_ready !== 1'b1) @(posedge clk);
            @(negedge clk);          // accepting posedge has passed
            seg_valid = 1'b0;
        end
    endtask

    task start_line;
        begin
            @(negedge clk);
            line_start = 1'b1;
            @(negedge clk);
            line_start = 1'b0;
        end
    endtask

    task idle(input integer n);
        integer i;
        begin
            for (i = 0; i < n; i = i + 1) @(negedge clk);
        end
    endtask

    // pix_ready low for exactly n cycles
    task stall(input integer n);
        integer i;
        begin
            @(negedge clk);
            pix_ready = 1'b0;
            for (i = 1; i < n; i = i + 1) @(negedge clk);
            @(negedge clk);
            pix_ready = 1'b1;
        end
    endtask

    task wait_line_end;
        integer d0, e0, guard;
        begin
            d0 = done_seen; e0 = err_seen; guard = 0;
            @(negedge clk);
            while (done_seen == d0 && err_seen == e0 && guard < 500) begin
                @(negedge clk);
                guard = guard + 1;
            end
            if (guard >= 500) begin
                $display("ERROR @cyc %0d: wait_line_end timeout", cyc);
                errors = errors + 1;
            end
        end
    endtask

    task check_counts(input integer exp_done, input integer exp_err);
        begin
            if (done_seen !== exp_done || err_seen !== exp_err) begin
                $display("ERROR @cyc %0d: done=%0d (exp %0d) err=%0d (exp %0d)",
                         cyc, done_seen, exp_done, err_seen, exp_err);
                errors = errors + 1;
            end
        end
    endtask

    // check that pixels [base, base+n) arrived on consecutive cycles
    task check_contiguous(input integer base, input integer n);
        integer i;
        begin
            for (i = 1; i < n; i = i + 1) begin
                if (pix_cyc[base+i] - pix_cyc[base+i-1] !== 1) begin
                    $display("ERROR: pixel %0d not contiguous (cyc %0d -> %0d)",
                             base+i, pix_cyc[base+i-1], pix_cyc[base+i]);
                    errors = errors + 1;
                end
            end
        end
    endtask

    // ------------------------------------------------------------------
    // Scenario groups
    // ------------------------------------------------------------------
    initial begin
        $dumpfile("build/rle_decoder_tb.vcd");
        $dumpvars(0, tb_rle_decoder);

        rst        = 1'b1;
        seg_valid  = 1'b0;
        seg_color  = {COLOR_W{1'b0}};
        seg_len    = {LEN_W{1'b0}};
        pix_ready  = 1'b1;
        line_start = 1'b0;
        idle(4);
        rst = 1'b0;
        idle(2);

        // ----------------------------------------------------------
        $display("[%0d] GROUP A: exact fill, streaming, 1 pixel/cycle", cyc);
        // ----------------------------------------------------------
        // line 1: 3+4+1 = 8 exactly
        push_run(8'h11, 3); push_run(8'h22, 4); push_run(8'h33, 1);
        send_seg(8'h11, 3);
        start_line;
        send_seg(8'h22, 4);
        send_seg(8'h33, 1);
        wait_line_end;
        check_counts(1, 0);
        check_contiguous(0, 8);          // no bubbles once streaming

        // line 2: a single run fills the whole line exactly
        push_run(8'h77, 8);
        send_seg(8'h77, 8);
        start_line;
        wait_line_end;
        check_counts(2, 0);
        check_contiguous(8, 8);

        // ----------------------------------------------------------
        $display("[%0d] GROUP B: stalls (output + input backpressure)", cyc);
        // ----------------------------------------------------------
        // line 3: 5+3 = 8, with pix_ready stalls; segment 0x66 is next
        // line's data, pushed early to prove the waiting slot holds it
        // across the line boundary and backpressures the input.
        push_run(8'h44, 5); push_run(8'h55, 3);
        push_run(8'h66, 8);
        fork
            begin
                send_seg(8'h44, 5);
                start_line;
                send_seg(8'h55, 3);
                send_seg(8'h66, 8);   // held off by backpressure, sits in wait
            end
            begin
                while (!pix_valid) @(negedge clk);
                stall(2);             // stall mid-run
                idle(2);
                stall(1);             // stall again near run boundary
            end
        join
        wait_line_end;                // line 3 done
        check_counts(3, 0);
        start_line;                   // line 4: 0x66 x8, already buffered
        wait_line_end;
        check_counts(4, 0);
        if (bp_seen == 0) begin
            $display("ERROR: input backpressure never observed in group B");
            errors = errors + 1;
        end

        // ----------------------------------------------------------
        $display("[%0d] GROUP C: zero-length segments", cyc);
        // ----------------------------------------------------------
        // line 5: 2 + (0) + 2 + (0) + 4 = 8
        push_run(8'h10, 2); push_run(8'h20, 2); push_run(8'h40, 4);
        send_seg(8'h10, 2);
        start_line;
        send_seg(8'h00, 0);           // zero-length: swallowed at accept
        if (dut.wait_valid !== 1'b0) begin
            $display("ERROR @cyc %0d: zero-length segment occupied storage", cyc);
            errors = errors + 1;
        end
        send_seg(8'h20, 2);
        send_seg(8'h30, 0);           // zero-length again
        send_seg(8'h40, 4);
        wait_line_end;
        check_counts(5, 0);

        // ----------------------------------------------------------
        $display("[%0d] GROUP D: overrun -> error, abort, resync", cyc);
        // ----------------------------------------------------------
        // line 6: 6 pixels fit, then a run of 3 with only 2 left -> error.
        // Only the 6 good pixels appear; 0xbb must never be emitted.
        push_run(8'haa, 6);
        send_seg(8'haa, 6);
        start_line;
        send_seg(8'hbb, 3);
        wait_line_end;                // returns on err_overflow
        check_counts(5, 1);

        // line 7: resynchronize -- clean line, no residual color
        push_run(8'hcc, 8);
        send_seg(8'hcc, 8);
        start_line;
        wait_line_end;
        check_counts(6, 1);

        // line 8: a run longer than the whole line errors immediately,
        // zero pixels emitted
        send_seg(8'hdd, 20);
        start_line;
        wait_line_end;                // returns on err_overflow
        check_counts(6, 2);

        // line 9: resync again, exact fill
        push_run(8'hee, 8);
        send_seg(8'hee, 8);
        start_line;
        wait_line_end;
        check_counts(7, 2);

        // ----------------------------------------------------------
        idle(5);
        if (exp_head !== exp_tail) begin
            $display("ERROR: %0d expected pixels never emitted", exp_tail - exp_head);
            errors = errors + 1;
        end
        if (errors == 0)
            $display("TEST PASSED: %0d pixels, %0d lines done, %0d overrun errors, all checks clean",
                     pix_cnt, done_seen, err_seen);
        else
            $display("TEST FAILED: %0d error(s)", errors);
        $finish;
    end

    // watchdog
    initial begin
        #200000;
        $display("TEST FAILED: watchdog timeout");
        $finish;
    end

endmodule
