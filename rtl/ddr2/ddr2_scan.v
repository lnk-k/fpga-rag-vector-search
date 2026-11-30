`timescale 1ns/1ps
// Variable-row (1..131072) x 512-byte DDR2 corpus scanner with configurable MAC
// parallelism (LANES = 1, 4, 8, 16) and on-chip scan/stall performance counters.
// One MIG burst contains 16 signed INT8 lanes (128 bits); 32 bursts per row.
module ddr2_scan #(parameter LANES = 16, parameter USE_DSP = 0) (
    input  wire                   clk,
    input  wire                   rst,
    input  wire                   start,
    input  wire                   row_we,
    input  wire                   query_we,
    input  wire [17:0]            num_rows,
    input  wire [16:0]            write_row_id,
    input  wire [8:0]             load_col,
    input  wire [7:0]             load_data,
    output wire                   load_ready,
    input  wire [3:0]             rank_index,
    output reg                    done,
    output wire [31:0]            ranked_id,
    output wire signed [31:0]     ranked_score,
    output reg  [31:0]            scan_cycles,
    output reg  [31:0]            wait_cycles,
    output wire [31:0]            read_bursts,
    input  wire                   cmd_ready,
    input  wire                   data_ready,
    input  wire                   read_valid,
    input  wire [127:0]           read_data,
    output wire [127:0]           write_data,
    output wire [26:0]            addr,
    output wire                   wr,
    output wire                   rd
);
    localparam SUB_BITS      = (LANES == 16) ? 0 : (LANES == 8) ? 1 : (LANES == 4) ? 2 : 4;
    localparam BEATS_PER_ROW = 512 / LANES;
    localparam ROW_BEAT_BITS = 5 + SUB_BITS;

    // Pack 16 incoming INT8 bytes into one 128-bit DDR2 write burst.
    reg [119:0] packed_bytes;
    wire word_end = &load_col[3:0];
    assign load_ready = !row_we || !word_end || (cmd_ready && data_ready);
    assign wr = row_we && word_end && load_ready;
    assign write_data = {load_data, packed_bytes};
    always @(posedge clk)
        if (row_we && !word_end)
            packed_bytes[load_col[3:0]*8 +: 8] <= load_data;

    reg        scanning;
    reg [17:0] active_rows;
    wire [22:0] total_words = {active_rows, 5'b0};
    reg [22:0] issued, returned;
    reg [26:0] consumed;
    wire [22:0] consumed_words = consumed >> SUB_BITS;
    // Reserve space at command acceptance, including reads still in flight.
    wire [22:0] reserved = issued - consumed_words;
    assign rd = scanning && (issued < total_words) && (reserved < 64);
    wire [21:0] burst_addr = scanning ? issued[21:0] : {write_row_id, load_col[8:4]};
    assign addr = {2'b00, burst_addr, 3'b000};
    wire take_beat = scanning && (consumed_words < returned);
    assign read_bursts = {9'b0, returned};

    (* ram_style="block" *) reg [127:0] buffer_mem [0:63];
    wire [127:0] query_word_next;
    genvar b;
    generate
        for (b = 0; b < 16; b = b + 1) begin : qbank
            reg [7:0] mem [0:31];
            always @(posedge clk) begin
                if (query_we && load_col[3:0] == b[3:0])
                    mem[load_col[8:4]] <= load_data;
            end
            assign query_word_next[b*8 +: 8] = mem[consumed_words[4:0]];
        end
    endgenerate

    reg [127:0] row_word, query_word;
    reg [16:0]  row_id;
    reg         valid, last;
    wire        score_valid;
    wire [31:0] score_id;

    always @(posedge clk) begin
        if (read_valid && scanning) buffer_mem[returned[5:0]] <= read_data;
        if (take_beat) begin
            row_word <= buffer_mem[consumed_words[5:0]];
            query_word <= query_word_next;
            row_id <= consumed_words[21:5];
            last <= (consumed[ROW_BEAT_BITS-1:0] == (BEATS_PER_ROW - 1));
        end
    end

    wire [LANES*8-1:0] row_slice, query_slice;
    generate
        if (LANES == 16) begin : gen_full_word
            assign row_slice = row_word;
            assign query_slice = query_word;
        end else begin : gen_sub_word
            reg [SUB_BITS-1:0] sub_idx;
            always @(posedge clk) begin
                if (take_beat) sub_idx <= consumed[SUB_BITS-1:0];
            end
            assign row_slice = row_word[sub_idx * (LANES * 8) +: LANES * 8];
            assign query_slice = query_word[sub_idx * (LANES * 8) +: LANES * 8];
        end
    endgenerate

    wire [31:0] last_row_id = {14'b0, active_rows} - 32'd1;

    always @(posedge clk) begin
        if (rst) begin
            scanning <= 0;
            active_rows <= 0;
            issued <= 0;
            returned <= 0;
            consumed <= 0;
            valid <= 0;
            done <= 0;
            scan_cycles <= 0;
            wait_cycles <= 0;
        end else if (start) begin
            scanning <= (num_rows != 0);
            active_rows <= num_rows;
            issued <= 0;
            returned <= 0;
            consumed <= 0;
            valid <= 0;
            done <= 0;
            scan_cycles <= 0;
            wait_cycles <= 0;
        end else begin
            if (rd && cmd_ready) issued <= issued + 1'b1;
            if (scanning && read_valid) returned <= returned + 1'b1;
            if (take_beat) consumed <= consumed + 1'b1;
            valid <= take_beat;

            if (scanning) begin
                scan_cycles <= scan_cycles + 1'b1;
                if ((consumed_words < total_words) && !take_beat)
                    wait_cycles <= wait_cycles + 1'b1;
            end

            if (scanning && score_valid && (score_id == last_row_id)) begin
                done <= 1'b1;
                scanning <= 1'b0;
            end else begin
                done <= 1'b0;
            end
        end
    end

    dot_top10_wide #(.LANES(LANES), .USE_DSP(USE_DSP)) mac (
        .clk(clk), .rst(rst || start), .valid(valid), .last(last),
        .query_vec(query_slice), .row_vec(row_slice), .row_id({15'b0, row_id}),
        .rank_index(rank_index), .score_valid(score_valid), .score_id(score_id),
        .score(), .rank_valid(), .ranked_id(ranked_id), .ranked_score(ranked_score)
    );
endmodule
