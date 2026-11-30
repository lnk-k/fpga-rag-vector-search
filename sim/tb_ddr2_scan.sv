`timescale 1ns/1ps
module tb_ddr2_scan #(parameter LANES = 16);
    reg clk = 0, rst = 1, start = 0, row_we = 0, query_we = 0;
    reg [17:0] num_rows = 32;
    reg [16:0] write_row_id = 0;
    reg [8:0]  load_col = 0;
    reg [7:0]  load_data = 0;
    reg [3:0]  rank_index = 0;
    wire load_ready, done, wr, rd;
    wire [31:0] ranked_id, scan_cycles, wait_cycles, read_bursts;
    wire signed [31:0] ranked_score;
    wire [127:0] write_data;
    wire [26:0] addr;
    reg [127:0] memory [0:1023];
    reg [7:0] rows [0:16383], query [0:511];
    reg [31:0] ids [0:9];
    reg signed [31:0] scores [0:9];
    integer tick = 0, sent = 0, received = 0, writes = 0;
    reg [9:0] queue [0:1023];
    wire cmd_ready = tick % 9 < 6;
    wire data_ready = tick % 11 > 4;
    wire read_valid = received < sent && tick % 179 < 37;
    wire [127:0] read_data = memory[queue[received % 1024]];

    ddr2_scan #(.LANES(LANES)) dut (.*);
    always #5 clk = ~clk;

    always @(posedge clk) begin
        tick <= tick + 1;
        if ((wr || rd) && (addr >= 8192 || addr[2:0] != 0)) $fatal(1, "bad address");
        if (wr) begin
            if (!data_ready || !cmd_ready) $fatal(1, "write during stall");
            memory[addr >> 3] <= write_data;
            writes <= writes + 1;
        end
        if (rd && cmd_ready) begin
            queue[sent % 1024] <= addr >> 3;
            sent <= sent + 1;
        end
        if (read_valid) received <= received + 1;
        if (tick > 120000) $fatal(1, "timeout");
    end

    initial begin
        $readmemh("rows.hex", rows);
        $readmemh("query.hex", query);
        $readmemh("top_ids.hex", ids);
        $readmemh("top_scores.hex", scores);
        @(negedge clk);
        rst = 0;
        row_we = 1;
        for (integer r = 0; r < 32; r = r + 1) begin
            write_row_id = r;
            for (integer c = 0; c < 512; c = c + 1) begin
                load_col = c;
                load_data = rows[r * 512 + c];
                do @(posedge clk); while (!load_ready);
                @(negedge clk);
            end
        end
        row_we = 0;
        if (writes != 1024) $fatal(1, "missing writes");

        // Run 0: 32 rows with StoryCut query; Run 1: 32 rows with zero query; Run 2: N=3 (<10) rows
        for (integer run = 0; run < 3; run = run + 1) begin
            num_rows = (run == 2) ? 18'd3 : 18'd32;
            query_we = 1;
            for (integer i = 0; i < 512; i = i + 1) begin
                load_col = i;
                load_data = (run == 0) ? query[i] : 8'h00;
                @(negedge clk);
            end
            query_we = 0;
            start = 1;
            @(negedge clk);
            start = 0;
            wait(done);
            if (read_bursts != num_rows * 32)
                $fatal(1, "run %0d bad read_bursts=%0d", run, read_bursts);
            if (scan_cycles == 0 || wait_cycles >= scan_cycles)
                $fatal(1, "run %0d bad counters scan=%0d wait=%0d", run, scan_cycles, wait_cycles);
            for (integer i = 0; i < ((run == 2) ? 3 : 10); i = i + 1) begin
                rank_index = i;
                #1;
                if (ranked_id !== (run == 0 ? ids[i] : i) ||
                    ranked_score !== (run == 0 ? scores[i] : 0))
                    $fatal(1, "run %0d bad rank %0d: %0d %0d", run, i, ranked_id, ranked_score);
            end
            @(negedge clk);
        end
        $display("PASS: DDR2 scan with backpressure");
        $finish;
    end
endmodule
