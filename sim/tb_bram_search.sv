`timescale 1ns/1ps
module tb_bram_search;
    reg clk = 0, rst = 1, start = 0, row_we = 0, query_we = 0;
    reg [13:0] load_addr;
    reg [7:0] load_data;
    reg [3:0] rank_index = 0;
    wire busy, done, rank_valid;
    wire [31:0] ranked_id;
    wire signed [31:0] ranked_score;
    reg [7:0] rows [0:16383], query [0:511];
    reg [31:0] ids [0:9];
    reg signed [31:0] scores [0:9];
    integer i, run;
    always #5 clk = ~clk;
    bram_search dut (.*);
    initial begin
        #1000000;
        $fatal(1, "Scan timed out");
    end
    initial begin
        $readmemh("rows.hex", rows);
        $readmemh("query.hex", query);
        $readmemh("top_ids.hex", ids);
        $readmemh("top_scores.hex", scores);
        @(negedge clk);
        rst = 0;
        row_we = 1;
        for (i = 0; i < 16384; i = i + 1) begin
            load_addr = i;
            load_data = rows[i];
            @(negedge clk);
        end
        row_we = 0;
        for (run = 0; run < 2; run = run + 1) begin
            query_we = 1;
            for (i = 0; i < 512; i = i + 1) begin
                load_addr = i;
                // A second, zero query exercises replacement and ranking reset.
                load_data = run == 0 ? query[i] : 0;
                @(negedge clk);
            end
            query_we = 0;
            start = 1;
            @(negedge clk);
            start = 0;
            if (busy !== 1) $fatal(1, "Start was not accepted");
            wait(done === 1);
            for (i = 0; i < 10; i = i + 1) begin
                rank_index = i;
                #1;
                if (rank_valid !== 1 || ranked_id !== (run == 0 ? ids[i] : i) ||
                    ranked_score !== (run == 0 ? scores[i] : 0))
                    $fatal(1, "Query %0d rank %0d mismatch: id=%0d score=%0d",
                           run, i, ranked_id, ranked_score);
            end
            @(negedge clk);
        end
        $display("PASS: BRAM scan and query reload");
        $finish;
    end
endmodule
