`timescale 1ns/1ps
module tb_dot_wide #(parameter LANES = 16);
    reg clk = 0, rst = 1, valid = 0, last = 0;
    reg [LANES*8-1:0] query_vec = 0, row_vec = 0;
    reg [31:0] row_id = 0;
    reg [3:0] rank_index = 0;

    wire score_valid, rank_valid;
    wire [31:0] score_id, ranked_id;
    wire signed [31:0] score, ranked_score;

    reg [7:0] query_mem [0:511];
    reg [7:0] row_mem [0:16383];
    reg signed [31:0] expected [0:31];
    reg [31:0] top_ids [0:9];
    reg signed [31:0] top_scores [0:9];

    integer checked_rows = 0;
    integer n, beat, lane, cur_row;
    localparam BEATS_PER_ROW = 512 / LANES;

    dot_top10_wide #(.LANES(LANES)) dut (.*);
    always #5 clk = ~clk;

    // Score monitor for Phase 1 (StoryCut 32 rows)
    reg check_storycut = 1;
    always @(posedge clk) begin
        if (!rst && check_storycut && score_valid) begin
            if (score_id >= 32 || score !== expected[score_id])
                $fatal(1, "FAIL LANES=%0d row=%0d score=%0d expected=%0d",
                       LANES, score_id, score, expected[score_id]);
            if (checked_rows == 0)
                $display("LANES=%0d first row %0d: score=%0d", LANES, score_id, score);
            checked_rows <= checked_rows + 1;
        end
    end

    task wait_cycles(input integer count);
        integer k;
        begin
            for (k = 0; k < count; k = k + 1) @(negedge clk);
        end
    endtask

    initial begin
        $readmemh("query.hex", query_mem);
        $readmemh("rows.hex", row_mem);
        $readmemh("scores.hex", expected);
        $readmemh("top_ids.hex", top_ids);
        $readmemh("top_scores.hex", top_scores);

        @(negedge clk);
        rst = 0;

        // Phase 1: Full 32 x 512 StoryCut fixture with mid-row bubbles (valid=0, last=1)
        for (n = 0; n < 32; n = n + 1) begin
            cur_row = (31 + n) % 32;
            for (beat = 0; beat < BEATS_PER_ROW; beat = beat + 1) begin
                if (beat == BEATS_PER_ROW / 2) begin
                    valid = 0;
                    last = 1;  // Invalid beat must not end the row
                    row_id = cur_row;
                    @(negedge clk);
                end
                valid = 1;
                last = (beat == BEATS_PER_ROW - 1);
                row_id = cur_row;
                for (lane = 0; lane < LANES; lane = lane + 1) begin
                    query_vec[lane*8 +: 8] = query_mem[beat*LANES + lane];
                    row_vec[lane*8 +: 8] = row_mem[cur_row*512 + beat*LANES + lane];
                end
                @(negedge clk);
            end
        end
        valid = 0;
        last = 0;
        wait_cycles(8);

        if (checked_rows != 32)
            $fatal(1, "LANES=%0d checked_rows=%0d expected 32", LANES, checked_rows);

        for (n = 0; n < 10; n = n + 1) begin
            rank_index = n;
            #1;
            if (rank_valid !== 1 || ranked_id !== top_ids[n] || ranked_score !== top_scores[n])
                $fatal(1, "LANES=%0d Top-10 mismatch at rank %0d: got (%0d,%0d) exp (%0d,%0d)",
                       LANES, n, ranked_id, ranked_score, top_ids[n], top_scores[n]);
        end

        // Phase 2: Short query (N=3 < 10), all-negative scores, extreme INT8, tie-breaking,
        // tail zero-padding (only 3 active lanes in last beat), best row last.
        check_storycut = 0;
        rst = 1;
        @(negedge clk);
        rst = 0;

        // Row 2: beat 0 all (-128 * 127 = -16256), beat 1 tail 3 lanes (-128 * 127) + zero pad
        // Row 1: same score as Row 2 (tie: Row 1 must rank before Row 2)
        // Row 0: slightly higher negative score (-100) arrives last (must rank #0)
        begin : phase2
            reg signed [31:0] exp_neg;
            exp_neg = (LANES + 3) * (-128 * 127);

            // Row 2
            row_id = 2;
            valid = 1; last = 0;
            for (lane = 0; lane < LANES; lane = lane + 1) begin
                query_vec[lane*8 +: 8] = -8'sd128;
                row_vec[lane*8 +: 8] = 8'sd127;
            end
            @(negedge clk);
            last = 1;
            query_vec = 0; row_vec = 0;
            for (lane = 0; lane < 3; lane = lane + 1) begin
                query_vec[lane*8 +: 8] = -8'sd128;
                row_vec[lane*8 +: 8] = 8'sd127;
            end
            @(negedge clk);

            // Row 1 (tie with Row 2)
            row_id = 1;
            last = 0;
            for (lane = 0; lane < LANES; lane = lane + 1) begin
                query_vec[lane*8 +: 8] = -8'sd128;
                row_vec[lane*8 +: 8] = 8'sd127;
            end
            @(negedge clk);
            last = 1;
            query_vec = 0; row_vec = 0;
            for (lane = 0; lane < 3; lane = lane + 1) begin
                query_vec[lane*8 +: 8] = -8'sd128;
                row_vec[lane*8 +: 8] = 8'sd127;
            end
            @(negedge clk);

            // Row 0 (best negative score, arrives last, single beat with zero pad)
            row_id = 0;
            last = 1;
            query_vec = 0; row_vec = 0;
            query_vec[7:0] = -8'sd10;
            row_vec[7:0] = 8'sd10;
            @(negedge clk);

            valid = 0; last = 0;
            wait_cycles(8);

            for (n = 0; n < 10; n = n + 1) begin
                rank_index = n;
                #1;
                if (rank_valid !== (n < 3))
                    $fatal(1, "LANES=%0d short query rank_valid mismatch at %0d", LANES, n);
                if (n == 0 && (ranked_id !== 0 || ranked_score !== -100))
                    $fatal(1, "LANES=%0d short query rank 0 got (%0d,%0d)", LANES, ranked_id, ranked_score);
                if (n == 1 && (ranked_id !== 1 || ranked_score !== exp_neg))
                    $fatal(1, "LANES=%0d short query rank 1 got (%0d,%0d) exp (1,%0d)", LANES, ranked_id, ranked_score, exp_neg);
                if (n == 2 && (ranked_id !== 2 || ranked_score !== exp_neg))
                    $fatal(1, "LANES=%0d short query rank 2 got (%0d,%0d) exp (2,%0d)", LANES, ranked_id, ranked_score, exp_neg);
            end
        end

        $display("PASS: wide MAC LANES=%0d StoryCut + edge cases", LANES);
        $finish;
    end
endmodule
