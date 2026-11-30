`timescale 1ns/1ps
module tb_dot_product;
    reg clk = 0, rst = 1, valid = 0, last = 0;
    reg signed [7:0] query_value, row_value;
    wire signed [31:0] score;
    wire score_valid;
    reg [7:0] query_mem [0:511];
    reg [7:0] row_mem [0:16383];
    reg signed [31:0] expected [0:31];
    integer n, row_id, col;

    reg [3:0] rank_index = 0;
    wire rank_valid;
    wire [31:0] ranked_id;
    wire signed [31:0] ranked_score;
    reg [31:0] top_ids [0:9];
    reg signed [31:0] top_scores [0:9];

    dot_top10 dut (.*);
    always #5 clk = ~clk;

    task check_output(input bit expected_valid);
        @(posedge clk);
        #1;
        if (score_valid !== expected_valid ||
            (expected_valid && score !== expected[row_id]))
            $fatal(1, "FAIL row=%0d col=%0d valid=%b score=%0d expected=%0d",
                   row_id, col, score_valid, score, expected[row_id]);
    endtask

    initial begin
        $readmemh("query.hex", query_mem);
        $readmemh("rows.hex", row_mem);
        $readmemh("scores.hex", expected);
        $readmemh("top_ids.hex", top_ids);
        $readmemh("top_scores.hex", top_scores);
        @(negedge clk);
        rst = 0;
        for (n = 0; n < 32; n = n + 1) begin
            row_id = (31 + n) % 32;
            for (col = 0; col < 512; col = col + 1) begin
                if (col == 256) begin
                    valid = 0;
                    last = 1;  // An invalid beat must not end the row.
                    check_output(0);
                    @(negedge clk);
                end
                valid = 1;
                last = col == 511;
                query_value = query_mem[col];
                row_value = row_mem[row_id * 512 + col];
                check_output(last);
                @(negedge clk);
            end
            if (n == 0) $display("First row %0d: score=%0d", row_id, score);
        end
        $display("PASS: 32 rows");
        valid = 0;
        check_output(0);  // Allow the registered final score to enter the ranking.
        for (n = 0; n < 10; n = n + 1) begin
            rank_index = n;
            #1;
            if (rank_valid !== 1 || ranked_id !== top_ids[n] || ranked_score !== top_scores[n])
                $fatal(1, "Top-10 mismatch at rank %0d", n);
        end

        // New query: three one-element rows, with a tie and the best row last.
        @(negedge clk);
        rst = 1;
        @(negedge clk);
        rst = 0;
        valid = 1;
        last = 1;
        query_value = 1;
        for (n = 2; n >= 0; n = n - 1) begin
            row_id = n;
            row_value = n == 0 ? -1 : -2;
            @(negedge clk);
        end
        valid = 0;
        @(negedge clk);
        for (n = 0; n < 10; n = n + 1) begin
            rank_index = n;
            #1;
            if (rank_valid !== (n < 3) || (n < 3 &&
                (ranked_id !== n || ranked_score !== (n == 0 ? -1 : -2))))
                $fatal(1, "Short query mismatch at rank %0d", n);
        end
        $display("PASS: StoryCut Top-10 and short query");
        $finish;
    end
endmodule
