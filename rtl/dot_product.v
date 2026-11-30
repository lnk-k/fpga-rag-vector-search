`timescale 1ns/1ps
module dot_product (
    input  wire               clk,
    input  wire               rst,
    input  wire               valid,
    input  wire               last,
    input  wire signed [7:0]  query_value,
    input  wire signed [7:0]  row_value,
    output reg                score_valid,
    output reg signed [31:0]  score
);
    reg  signed [31:0] accumulator;
    wire signed [15:0] product = query_value * row_value;
    wire signed [31:0] next_sum = accumulator + product;

    always @(posedge clk) begin
        if (rst) begin
            accumulator <= 0;
            score <= 0;
            score_valid <= 0;
        end else begin
            score_valid <= valid && last;
            if (valid) begin
                if (last) begin
                    score <= next_sum;
                    accumulator <= 0;
                end else begin
                    accumulator <= next_sum;
                end
            end
        end
    end
endmodule
