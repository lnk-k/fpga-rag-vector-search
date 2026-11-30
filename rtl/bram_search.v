`timescale 1ns/1ps
// Fixed StoryCut prototype: 32 rows, 512 signed bytes per row.
// Load the complete corpus and query while idle; pulse start once to scan.
module bram_search (
    input wire clk, rst, start,
    input wire row_we, query_we,
    input wire [13:0] load_addr,
    input wire [7:0] load_data,
    input wire [3:0] rank_index,
    output wire busy,
    output reg done,
    output wire rank_valid,
    output wire [31:0] ranked_id,
    output wire signed [31:0] ranked_score
);
    localparam IDLE = 0, READ = 1, DRAIN = 2;
    reg [1:0] state;
    reg [13:0] addr;
    wire launch = !rst && state == IDLE && start;
    assign busy = state != IDLE;

    (* ram_style = "block" *) reg [7:0] rows [0:16383];
    (* ram_style = "block" *) reg [7:0] query [0:511];
    reg signed [7:0] row_value, query_value;
    always @(posedge clk) begin
        if (!busy && !rst && row_we) rows[load_addr] <= load_data;
        if (!busy && !rst && query_we) query[load_addr[8:0]] <= load_data;
        if (state == READ) begin
            row_value <= rows[addr];
            query_value <= query[addr[8:0]];
        end
    end

    reg valid, last;
    reg [4:0] row_id;
    wire score_valid;
    reg final_score_pending;
    always @(posedge clk) begin
        if (rst) begin
            state <= IDLE;
            addr <= 0;
            valid <= 0;
            final_score_pending <= 0;
            done <= 0;
        end else begin
            done <= 0;
            valid <= state == READ;
            if (launch) begin
                addr <= 0;
                state <= READ;
            end
            if (state == READ) begin
                // Register metadata on the same edge as the synchronous RAM read.
                last <= &addr[8:0];
                row_id <= addr[13:9];
                addr <= addr + 1'b1;
                if (&addr) state <= DRAIN;
            end
            final_score_pending <= valid && last && (&row_id);
            if (final_score_pending && score_valid) begin
                // Top-10 consumes the registered final score on this edge.
                state <= IDLE;
                done <= 1;
            end
        end
    end

    dot_top10 search (.clk(clk), .rst(rst || launch), .valid(valid), .last(last),
        .query_value(query_value), .row_value(row_value), .row_id({27'b0, row_id}),
        .rank_index(rank_index), .score_valid(score_valid), .score(),
        .rank_valid(rank_valid), .ranked_id(ranked_id), .ranked_score(ranked_score));
endmodule
