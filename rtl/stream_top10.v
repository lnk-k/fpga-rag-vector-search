`timescale 1ns/1ps
module stream_top10 (
    input wire clk, rst, valid,
    input wire [31:0] row_id,
    input wire signed [31:0] score,
    input wire [3:0] rank_index,
    output wire rank_valid,
    output wire [31:0] ranked_id,
    output wire signed [31:0] ranked_score
);
    reg [3:0] count;
    reg [31:0] ids [0:9];
    reg signed [31:0] scores [0:9];
    integer pos, i, j;
    always @* begin
        pos = 10;
        for (i = 9; i >= 0; i = i - 1)
            if (i >= count || score > scores[i] ||
                (score == scores[i] && row_id < ids[i]))
                pos = i;
    end

    always @(posedge clk) begin
        if (rst) begin
            count <= 0;
        end else if (valid && pos < 10) begin
            for (j = 1; j < 10; j = j + 1)
                if (j > pos) begin
                    ids[j] <= ids[j-1];
                    scores[j] <= scores[j-1];
                end
            ids[pos] <= row_id;
            scores[pos] <= score;
            if (count < 10) count <= count + 1'b1;
        end
    end

    assign rank_valid = rank_index < count;
    assign ranked_id = rank_valid ? ids[rank_index] : 0;
    assign ranked_score = rank_valid ? scores[rank_index] : 0;
endmodule
