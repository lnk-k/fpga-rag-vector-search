`timescale 1ns/1ps
module dot_top10_wide #(parameter LANES = 16, parameter USE_DSP = 0) (
    input  wire                   clk,
    input  wire                   rst,
    input  wire                   valid,
    input  wire                   last,
    input  wire [LANES*8-1:0]     query_vec,
    input  wire [LANES*8-1:0]     row_vec,
    input  wire [31:0]            row_id,
    input  wire [3:0]             rank_index,
    output wire                   score_valid,
    output wire [31:0]            score_id,
    output wire signed [31:0]     score,
    output wire                   rank_valid,
    output wire [31:0]            ranked_id,
    output wire signed [31:0]     ranked_score
);
    dot_product_wide #(.LANES(LANES), .USE_DSP(USE_DSP)) mac (
        .clk(clk), .rst(rst), .valid(valid), .last(last),
        .query_vec(query_vec), .row_vec(row_vec), .row_id(row_id),
        .score_valid(score_valid), .score_id(score_id), .score(score)
    );
    stream_top10 ranks (
        .clk(clk), .rst(rst), .valid(score_valid),
        .row_id(score_id), .score(score), .rank_index(rank_index),
        .rank_valid(rank_valid), .ranked_id(ranked_id), .ranked_score(ranked_score)
    );
endmodule
