`timescale 1ns/1ps
module tb_ddr2_protocol;
    localparam TICKS = 4;  // Fast UART for bit-level simulation
    reg clk = 0, rst = 1, rx = 1;
    wire tx;

    wire start, row_we, query_we, load_ready, done, wr, rd;
    wire [17:0] num_rows;
    wire [16:0] write_row_id;
    wire [8:0]  load_col;
    wire [7:0]  load_data;
    wire [3:0]  rank_index;
    wire [31:0] ranked_id, scan_cycles, wait_cycles, read_bursts;
    wire signed [31:0] ranked_score;
    wire [127:0] write_data;
    wire [26:0]  addr;

    // Simple stalled DDR2 behavioral model (up to 32 rows = 1024 words)
    reg [127:0] memory [0:1023];
    reg [9:0] queue [0:1023];
    integer tick = 0, sent = 0, received = 0;
    wire cmd_ready = (tick % 5) < 4;
    wire data_ready = (tick % 7) > 1;
    wire read_valid = (received < sent) && ((tick % 11) < 7);
    wire [127:0] read_data = memory[queue[received % 1024]];

    ddr2_protocol #(.TICKS(TICKS), .LANES(16), .IDLE_TIMEOUT(2000)) proto (
        .clk(clk), .rst(rst), .rx(rx), .tx(tx),
        .start(start), .row_we(row_we), .query_we(query_we), .load_ready(load_ready),
        .num_rows(num_rows), .write_row_id(write_row_id), .load_col(load_col), .load_data(load_data),
        .rank_index(rank_index), .done(done), .ranked_id(ranked_id), .ranked_score(ranked_score),
        .scan_cycles(scan_cycles), .wait_cycles(wait_cycles), .read_bursts(read_bursts)
    );

    ddr2_scan #(.LANES(16)) scan (
        .clk(clk), .rst(rst), .start(start), .row_we(row_we), .query_we(query_we),
        .num_rows(num_rows), .write_row_id(write_row_id), .load_col(load_col), .load_data(load_data),
        .load_ready(load_ready), .rank_index(rank_index), .done(done),
        .ranked_id(ranked_id), .ranked_score(ranked_score),
        .scan_cycles(scan_cycles), .wait_cycles(wait_cycles), .read_bursts(read_bursts),
        .cmd_ready(cmd_ready), .data_ready(data_ready), .read_valid(read_valid),
        .read_data(read_data), .write_data(write_data), .addr(addr), .wr(wr), .rd(rd)
    );

    always #5 clk = ~clk;
    always @(posedge clk) begin
        tick <= tick + 1;
        if (wr) memory[addr >> 3] <= write_data;
        if (rd && cmd_ready) begin
            queue[sent % 1024] <= addr >> 3;
            sent <= sent + 1;
        end
        if (read_valid) received <= received + 1;
        if (tick > 2000000) $fatal(1, "timeout");
    end

    function [7:0] crc8(input [7:0] prior, input [7:0] data);
        integer i;
        begin
            crc8 = prior ^ data;
            for (i = 0; i < 8; i = i + 1)
                crc8 = (crc8 << 1) ^ (crc8[7] ? 8'h07 : 8'h00);
        end
    endfunction

    task send_byte(input [7:0] b);
        integer i;
        begin
            rx = 0; repeat (TICKS) @(posedge clk);
            for (i = 0; i < 8; i = i + 1) begin
                rx = b[i]; repeat (TICKS) @(posedge clk);
            end
            rx = 1; repeat (TICKS) @(posedge clk);
        end
    endtask

    task recv_byte(output [7:0] b);
        integer i;
        begin
            while (tx !== 1'b0) @(posedge clk);
            repeat (TICKS / 2) @(posedge clk);
            for (i = 0; i < 8; i = i + 1) begin
                repeat (TICKS) @(posedge clk);
                b[i] = tx;
            end
            repeat (TICKS) @(posedge clk);
        end
    endtask

    reg [7:0] rows [0:16383], query [0:511];
    reg [31:0] top_ids [0:9];
    reg signed [31:0] top_scores [0:9];
    reg [7:0] resp [0:127];

    task xfer_cmd(input [7:0] cmd, input [31:0] arg, input integer nbytes,
                  input integer row_offset, input bit is_query, input bit corrupt_crc,
                  output [7:0] status_out, output integer payload_len);
        reg [7:0] c, b;
        integer i, expected_len;
        begin
            c = 0;
            send_byte(8'ha5);
            send_byte(cmd);        c = crc8(c, cmd);
            send_byte(arg[7:0]);   c = crc8(c, arg[7:0]);
            send_byte(arg[15:8]);  c = crc8(c, arg[15:8]);
            send_byte(arg[23:16]); c = crc8(c, arg[23:16]);
            send_byte(arg[31:24]); c = crc8(c, arg[31:24]);
            for (i = 0; i < nbytes; i = i + 1) begin
                b = is_query ? query[i] : rows[row_offset + i];
                send_byte(b);
                c = crc8(c, b);
            end
            send_byte(corrupt_crc ? (c ^ 8'hff) : c);

            // Receive header: 5A cmd arg[3:0] status
            c = 0;
            for (i = 0; i < 7; i = i + 1) begin
                recv_byte(resp[i]);
                if (i > 0) c = crc8(c, resp[i]);
            end
            if (resp[0] !== 8'h5a || resp[1] !== cmd)
                $fatal(1, "bad header sync=%h cmd=%h", resp[0], resp[1]);
            status_out = resp[6];
            expected_len = (status_out == 0 && cmd == 4) ? 93 :
                           (status_out == 0 && cmd == 5) ? 16 : 0;
            payload_len = expected_len;
            for (i = 0; i < expected_len; i = i + 1) begin
                recv_byte(resp[7 + i]);
                c = crc8(c, resp[7 + i]);
            end
            recv_byte(b);
            if (b !== c) $fatal(1, "response CRC mismatch got=%h exp=%h", b, c);
        end
    endtask

    initial begin
        reg [7:0] st;
        integer plen, r, k;
        reg [31:0] rid, cyc, wcyc, bursts;
        reg signed [31:0] rsc;

        $readmemh("rows.hex", rows);
        $readmemh("query.hex", query);
        $readmemh("top_ids.hex", top_ids);
        $readmemh("top_scores.hex", top_scores);

        repeat (10) @(posedge clk);
        rst = 0;
        repeat (10) @(posedge clk);

        // 1. Bad CRC rejected (status 1)
        xfer_cmd(8'd1, 32'd32, 0, 0, 0, 1, st, plen);
        if (st !== 8'd1) $fatal(1, "expected bad CRC status 1, got %0d", st);

        // 2. RUN before load rejected (status 3)
        xfer_cmd(8'd4, 32'd0, 0, 0, 0, 0, st, plen);
        if (st !== 8'd3) $fatal(1, "expected not ready status 3, got %0d", st);

        // 3. BEGIN_LOAD(32)
        xfer_cmd(8'd1, 32'd32, 0, 0, 0, 0, st, plen);
        if (st !== 8'd0) $fatal(1, "BEGIN_LOAD failed: %0d", st);

        // 4. Out-of-order row rejected (status 2)
        xfer_cmd(8'd2, 32'd1, 512, 512, 0, 0, st, plen);
        if (st !== 8'd2) $fatal(1, "expected out-of-range status 2, got %0d", st);

        // 5. Load all 32 StoryCut rows via WRITE_BATCH (two 16-row batches; corrupt CRC on first attempt)
        xfer_cmd(8'd6, (32'd16 << 17) | 32'd0, 16 * 512, 0, 0, 1, st, plen);
        if (st !== 8'd1) $fatal(1, "expected batch bad CRC status 1, got %0d", st);
        xfer_cmd(8'd6, (32'd16 << 17) | 32'd0, 16 * 512, 0, 0, 0, st, plen);
        if (st !== 8'd0) $fatal(1, "WRITE_BATCH 0..15 failed: %0d", st);
        xfer_cmd(8'd6, (32'd16 << 17) | 32'd16, 16 * 512, 16 * 512, 0, 0, st, plen);
        if (st !== 8'd0) $fatal(1, "WRITE_BATCH 16..31 failed: %0d", st);

        // 6. Load query & RUN
        xfer_cmd(8'd3, 32'd0, 512, 0, 1, 0, st, plen);
        if (st !== 8'd0) $fatal(1, "WRITE_QUERY failed: %0d", st);

        xfer_cmd(8'd4, 32'd0, 0, 0, 0, 0, st, plen);
        if (st !== 8'd0 || plen !== 93) $fatal(1, "RUN failed: st=%0d plen=%0d", st, plen);
        if (resp[7] !== 8'd10) $fatal(1, "valid_count=%0d expected 10", resp[7]);
        for (k = 0; k < 10; k = k + 1) begin
            rid = {resp[8 + k*8 + 3], resp[8 + k*8 + 2], resp[8 + k*8 + 1], resp[8 + k*8 + 0]};
            rsc = {resp[8 + k*8 + 7], resp[8 + k*8 + 6], resp[8 + k*8 + 5], resp[8 + k*8 + 4]};
            if (rid !== top_ids[k] || rsc !== top_scores[k])
                $fatal(1, "rank %0d got (%0d,%0d) exp (%0d,%0d)", k, rid, rsc, top_ids[k], top_scores[k]);
        end
        cyc    = {resp[91], resp[90], resp[89], resp[88]};
        wcyc   = {resp[95], resp[94], resp[93], resp[92]};
        bursts = {resp[99], resp[98], resp[97], resp[96]};
        if (bursts !== 32'd1024 || cyc == 0)
            $fatal(1, "bad counters cyc=%0d wcyc=%0d bursts=%0d", cyc, wcyc, bursts);

        // 7. STATUS check
        xfer_cmd(8'd5, 32'd0, 0, 0, 0, 0, st, plen);
        if (st !== 8'd0 || plen !== 16) $fatal(1, "STATUS failed");

        $display("PASS: DDR2 v2 protocol StoryCut Top-10 + counters (cyc=%0d wait=%0d bursts=%0d)",
                 cyc, wcyc, bursts);
        $finish;
    end
endmodule
