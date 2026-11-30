`timescale 1ns/1ps
module dot_top10 (
    input wire clk, rst, valid, last,
    input wire signed [7:0] query_value, row_value,
    input wire [31:0] row_id,
    input wire [3:0] rank_index,
    output wire score_valid,
    output wire signed [31:0] score,
    output wire rank_valid,
    output wire [31:0] ranked_id,
    output wire signed [31:0] ranked_score
);
    reg [31:0] finished_id;
    always @(posedge clk)
        if (valid && last) finished_id <= row_id;

    dot_product mac (.clk(clk), .rst(rst), .valid(valid), .last(last),
        .query_value(query_value), .row_value(row_value), .score_valid(score_valid), .score(score));
    stream_top10 ranks (.clk(clk), .rst(rst), .valid(score_valid),
        .row_id(finished_id), .score(score), .rank_index(rank_index),
        .rank_valid(rank_valid), .ranked_id(ranked_id), .ranked_score(ranked_score));
endmodule
