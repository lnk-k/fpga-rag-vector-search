`timescale 1ns/1ps
// Parameterized multi-lane signed INT8 dot-product MAC with pipelined adder tree.
// Supports LANES = 1, 4, 8, 16 and USE_DSP = 0 (LUT) or 1 (DSP48E1).
// Fixed 4-cycle latency from valid input to score_valid.
module dot_product_wide #(
    parameter LANES   = 16,
    parameter USE_DSP = 0
) (
    input  wire                   clk,
    input  wire                   rst,
    input  wire                   valid,
    input  wire                   last,
    input  wire [LANES*8-1:0]     query_vec,
    input  wire [LANES*8-1:0]     row_vec,
    input  wire [31:0]            row_id,
    output reg                    score_valid,
    output reg  [31:0]            score_id,
    output reg  signed [31:0]     score
);
    localparam GROUPS = (LANES >= 4) ? (LANES / 4) : 1;

    // Stage 1: registered signed 8x8 -> 16-bit products (LUT or DSP48E1).
    wire signed [15:0] prod [0:LANES-1];
    reg                v1, l1;
    reg [31:0]         id1;

    genvar li;
    generate
        for (li = 0; li < LANES; li = li + 1) begin : gen_mul
            wire signed [7:0] q_lane = query_vec[li*8 +: 8];
            wire signed [7:0] r_lane = row_vec[li*8 +: 8];
            if (USE_DSP != 0) begin : dsp_mul
                (* use_dsp = "yes" *) reg signed [15:0] p_reg;
                always @(posedge clk) begin
                    if (valid) p_reg <= q_lane * r_lane;
                end
                assign prod[li] = p_reg;
            end else begin : lut_mul
                (* use_dsp = "no" *) reg signed [15:0] p_reg;
                always @(posedge clk) begin
                    if (valid) p_reg <= q_lane * r_lane;
                end
                assign prod[li] = p_reg;
            end
        end
    endgenerate

    // Stage 2: 4-way group sums (up to 4 groups for 16 lanes).
    reg signed [17:0] grp [0:GROUPS-1];
    reg               v2, l2;
    reg [31:0]        id2;

    genvar gi;
    generate
        if (LANES == 1) begin : gen_single
            always @(posedge clk) begin
                if (v1) grp[0] <= prod[0];
            end
        end else begin : gen_groups
            for (gi = 0; gi < GROUPS; gi = gi + 1) begin : grp_sum
                always @(posedge clk) begin
                    if (v1)
                        grp[gi] <= prod[gi*4] + prod[gi*4 + 1] + prod[gi*4 + 2] + prod[gi*4 + 3];
                end
            end
        end
    endgenerate

    // Stage 3: beat sum across groups.
    reg signed [20:0] beat_sum;
    reg               v3, l3;
    reg [31:0]        id3;

    // Stage 4: row accumulator.
    reg signed [31:0] accumulator;

    integer g;
    reg signed [20:0] group_total;

    always @(posedge clk) begin
        if (rst) begin
            v1 <= 0; l1 <= 0; id1 <= 0;
            v2 <= 0; l2 <= 0; id2 <= 0;
            v3 <= 0; l3 <= 0; id3 <= 0;
            beat_sum <= 0;
            accumulator <= 0;
            score <= 0;
            score_id <= 0;
            score_valid <= 0;
        end else begin
            // Stage 1 control
            v1 <= valid;
            l1 <= last;
            id1 <= row_id;

            // Stage 2 control
            v2 <= v1;
            l2 <= l1;
            id2 <= id1;

            // Stage 3: final beat reduction
            v3 <= v2;
            l3 <= l2;
            id3 <= id2;
            if (v2) begin
                group_total = 0;
                for (g = 0; g < GROUPS; g = g + 1)
                    group_total = group_total + grp[g];
                beat_sum <= group_total;
            end

            // Stage 4: accumulate across beats of a row
            score_valid <= v3 && l3;
            if (v3) begin
                if (l3) begin
                    score <= accumulator + beat_sum;
                    score_id <= id3;
                    accumulator <= 0;
                end else begin
                    accumulator <= accumulator + beat_sum;
                end
            end
        end
    end
endmodule
