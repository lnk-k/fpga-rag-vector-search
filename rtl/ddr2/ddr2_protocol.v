`timescale 1ns/1ps
// Scalable UART v2 protocol for 512-byte vector rows (up to 131,072 rows = 64 MiB).
// Request:  A5 cmd arg[3:0] [payload] CRC8
//   cmd 1 BEGIN_LOAD  : arg = target_rows (1..131072), 0 payload bytes
//   cmd 2 WRITE_ROW   : arg = row_id, 512 payload bytes
//   cmd 3 WRITE_QUERY : arg = 0, 512 payload bytes
//   cmd 4 RUN         : arg = 0, 0 payload bytes
//   cmd 5 STATUS      : arg = 0, 0 payload bytes
//   cmd 6 WRITE_BATCH : arg[16:0] = start_row, arg[23:17] = count (1..64),
//                       count * 512 payload bytes streamed to DDR2 on the fly
// Response: 5A cmd arg[3:0] status [payload] CRC8
module ddr2_protocol #(
    parameter TICKS = 50,
    parameter LANES = 16,
    parameter IDLE_TIMEOUT = 7500000
) (
    input  wire               clk,
    input  wire               rst,
    input  wire               rx,
    output wire               tx,
    output wire               start,
    output wire               row_we,
    output wire               query_we,
    input  wire               load_ready,
    output wire [17:0]        num_rows,
    output wire [16:0]        write_row_id,
    output wire [8:0]         load_col,
    output wire [7:0]         load_data,
    output reg  [3:0]         rank_index,
    input  wire               done,
    input  wire [31:0]        ranked_id,
    input  wire signed [31:0] ranked_score,
    input  wire [31:0]        scan_cycles,
    input  wire [31:0]        wait_cycles,
    input  wire [31:0]        read_bursts
);
    localparam [31:0] MAX_ROWS = 32'd131072;
    localparam BEGIN_LOAD = 1, WRITE_ROW = 2, WRITE_QUERY = 3, RUN = 4, STATUS = 5, WRITE_BATCH = 6;
    localparam SYNC = 0, RECEIVE = 1, CHECK = 2, COPY = 3, START = 4, WAIT_SCAN = 5, SEND = 6;

    reg [2:0] state;

    function [7:0] crc8(input [7:0] prior, input [7:0] data);
        integer i;
        begin
            crc8 = prior ^ data;
            for (i = 0; i < 8; i = i + 1)
                crc8 = (crc8 << 1) ^ (crc8[7] ? 8'h07 : 8'h00);
        end
    endfunction

    wire       rx_valid, tx_ready;
    wire [7:0] rx_data;
    reg  [7:0] tx_data;
    uart_phy #(TICKS) phy (
        .clk(clk), .rst(rst), .rx(rx), .tx(tx),
        .rx_valid(rx_valid), .rx_data(rx_data),
        .tx_valid(state == SEND), .tx_ready(tx_ready), .tx_data(tx_data)
    );

    reg [7:0]  command, crc, received_crc, status;
    reg [31:0] arg;
    reg [15:0] pos;
    reg [7:0]  payload [0:511];
    reg [17:0] target_rows, loaded_rows;
    reg        query_loaded;
    reg [2:0]  field_index;
    reg [31:0] idle_ticks;

    // Streaming DDR2 write state for WRITE_BATCH (up to 64 rows = 32 KiB per frame).
    reg        batch_ok;
    reg [6:0]  batch_count;
    reg [16:0] batch_row;
    reg [8:0]  batch_col;
    reg        batch_we_pulse;
    reg        batch_wr_pending;
    reg [16:0] batch_wr_row;
    reg [8:0]  batch_wr_col;
    reg [7:0]  batch_wr_byte;

    wire [15:0] batch_payload_len = {batch_count, 9'b0};
    wire [15:0] rx_crc_pos = (command == WRITE_ROW || command == WRITE_QUERY) ? 16'd517 :
                             (command == WRITE_BATCH) ? (16'd5 + batch_payload_len) : 16'd5;

    wire is_run_ok    = (command == RUN    && status == 0);
    wire is_status_ok = (command == STATUS && status == 0);
    wire [6:0] tx_crc_pos = is_run_ok ? 7'd100 : (is_status_ok ? 7'd23 : 7'd7);

    wire [3:0] valid_count = (target_rows < 18'd10) ? target_rows[3:0] : 4'd10;
    wire [31:0] status_flags = {16'b0, LANES[7:0], 6'b0, query_loaded,
                                (target_rows != 0 && loaded_rows == target_rows)};

    wire batch_active = (state == RECEIVE && command == WRITE_BATCH);
    assign start        = (state == START);
    assign row_we       = (state == COPY && command == WRITE_ROW) ||
                          batch_we_pulse || batch_wr_pending;
    assign query_we     = (state == COPY && command == WRITE_QUERY);
    assign num_rows     = target_rows;
    assign write_row_id = (batch_we_pulse || batch_wr_pending) ? batch_wr_row : arg[16:0];
    assign load_col     = (batch_we_pulse || batch_wr_pending) ? batch_wr_col : pos[8:0];
    assign load_data    = (batch_we_pulse || batch_wr_pending) ? batch_wr_byte : payload[pos[8:0]];

    wire [17:0] batch_end_row = {1'b0, arg[16:0]} + {11'b0, batch_count};

    always @* begin
        tx_data = 8'h00;
        case (pos[6:0])
            0: tx_data = 8'h5a;
            1: tx_data = command;
            2: tx_data = arg[7:0];
            3: tx_data = arg[15:8];
            4: tx_data = arg[23:16];
            5: tx_data = arg[31:24];
            6: tx_data = status;
            default: begin
                if (is_run_ok) begin
                    if (pos[6:0] == 7'd7)
                        tx_data = {4'b0, valid_count};
                    else if (pos[6:0] < 7'd88) begin
                        case (field_index)
                            0: tx_data = ranked_id[7:0];
                            1: tx_data = ranked_id[15:8];
                            2: tx_data = ranked_id[23:16];
                            3: tx_data = ranked_id[31:24];
                            4: tx_data = ranked_score[7:0];
                            5: tx_data = ranked_score[15:8];
                            6: tx_data = ranked_score[23:16];
                            default: tx_data = ranked_score[31:24];
                        endcase
                    end else begin
                        case (pos[6:0])
                            88: tx_data = scan_cycles[7:0];
                            89: tx_data = scan_cycles[15:8];
                            90: tx_data = scan_cycles[23:16];
                            91: tx_data = scan_cycles[31:24];
                            92: tx_data = wait_cycles[7:0];
                            93: tx_data = wait_cycles[15:8];
                            94: tx_data = wait_cycles[23:16];
                            95: tx_data = wait_cycles[31:24];
                            96: tx_data = read_bursts[7:0];
                            97: tx_data = read_bursts[15:8];
                            98: tx_data = read_bursts[23:16];
                            99: tx_data = read_bursts[31:24];
                            default: tx_data = 8'h00;
                        endcase
                    end
                end else if (is_status_ok) begin
                    case (pos[6:0])
                        7:  tx_data = target_rows[7:0];
                        8:  tx_data = target_rows[15:8];
                        9:  tx_data = {6'b0, target_rows[17:16]};
                        10: tx_data = 8'h00;
                        11: tx_data = loaded_rows[7:0];
                        12: tx_data = loaded_rows[15:8];
                        13: tx_data = {6'b0, loaded_rows[17:16]};
                        14: tx_data = 8'h00;
                        15: tx_data = status_flags[7:0];
                        16: tx_data = status_flags[15:8];
                        17: tx_data = status_flags[23:16];
                        18: tx_data = status_flags[31:24];
                        19: tx_data = scan_cycles[7:0];
                        20: tx_data = scan_cycles[15:8];
                        21: tx_data = scan_cycles[23:16];
                        22: tx_data = scan_cycles[31:24];
                        default: tx_data = 8'h00;
                    endcase
                end
            end
        endcase
        if (pos[6:0] == tx_crc_pos) tx_data = crc;
    end

    always @(posedge clk) begin
        batch_we_pulse <= 1'b0;
        if (batch_wr_pending && load_ready)
            batch_wr_pending <= 1'b0;

        if (rst) begin
            state <= SYNC;
            target_rows <= 0;
            loaded_rows <= 0;
            query_loaded <= 0;
            batch_ok <= 0;
            batch_count <= 0;
            batch_wr_pending <= 0;
        end else case (state)
            SYNC: if (rx_valid && rx_data == 8'ha5) begin
                state <= RECEIVE;
                pos <= 0;
                crc <= 0;
                idle_ticks <= 0;
                batch_ok <= 0;
                batch_count <= 0;
            end

            RECEIVE: if (rx_valid) begin
                idle_ticks <= 0;
                if (pos == 0) begin
                    command <= rx_data;
                    crc <= crc8(crc, rx_data);
                    pos <= pos + 1'b1;
                end else if (pos == rx_crc_pos) begin
                    received_crc <= rx_data;
                    state <= CHECK;
                end else begin
                    crc <= crc8(crc, rx_data);
                    pos <= pos + 1'b1;
                    case (pos)
                        1: arg[7:0]   <= rx_data;
                        2: arg[15:8]  <= rx_data;
                        3: begin
                            arg[23:16] <= rx_data;
                            if (command == WRITE_BATCH) begin
                                batch_count <= (rx_data[7:1] <= 7'd64) ? rx_data[7:1] : 7'd0;
                                batch_row <= {rx_data[0], arg[15:0]};
                                batch_col <= 9'd0;
                            end
                        end
                        4: begin
                            arg[31:24] <= rx_data;
                            if (command == WRITE_BATCH) begin
                                batch_ok <= (rx_data == 8'h00) &&
                                            (batch_count != 0) &&
                                            ({1'b0, batch_row} <= loaded_rows) &&
                                            (({1'b0, batch_row} + {11'b0, batch_count}) <= target_rows);
                            end
                        end
                        default: begin
                            if (command == WRITE_BATCH) begin
                                if (batch_ok) begin
                                    batch_wr_row <= batch_row;
                                    batch_wr_col <= batch_col;
                                    batch_wr_byte <= rx_data;
                                    if (&batch_col[3:0])
                                        batch_wr_pending <= 1'b1;
                                    else
                                        batch_we_pulse <= 1'b1;
                                    if (batch_col == 9'd511) begin
                                        batch_col <= 9'd0;
                                        batch_row <= batch_row + 1'b1;
                                    end else begin
                                        batch_col <= batch_col + 1'b1;
                                    end
                                end
                            end else begin
                                payload[pos - 16'd5] <= rx_data;
                            end
                        end
                    endcase
                end
            end else if (idle_ticks == IDLE_TIMEOUT) begin
                state <= SYNC;
            end else begin
                idle_ticks <= idle_ticks + 1'b1;
            end

            CHECK: if (!batch_wr_pending) begin
                pos <= 0;
                rank_index <= 0;
                field_index <= 0;
                state <= SEND;
                status <= 0;
                if (crc != received_crc) begin
                    status <= 1;
                end else case (command)
                    BEGIN_LOAD: begin
                        if (arg == 0 || arg > MAX_ROWS) begin
                            status <= 2;
                        end else begin
                            target_rows <= arg[17:0];
                            loaded_rows <= 0;
                            query_loaded <= 0;
                        end
                    end
                    WRITE_ROW: begin
                        if (arg >= {14'b0, target_rows} || arg > {14'b0, loaded_rows})
                            status <= 2;
                        else
                            state <= COPY;
                    end
                    WRITE_QUERY: begin
                        if (arg != 0) status <= 2;
                        else state <= COPY;
                    end
                    RUN: begin
                        if (target_rows != 0 && loaded_rows == target_rows && query_loaded)
                            state <= START;
                        else
                            status <= 3;
                    end
                    STATUS: begin
                        status <= 0;
                    end
                    WRITE_BATCH: begin
                        if (!batch_ok) begin
                            status <= 2;
                        end else if (batch_end_row > loaded_rows) begin
                            loaded_rows <= batch_end_row;
                        end
                    end
                    default: status <= 4;
                endcase
            end

            COPY: if (load_ready && pos == 16'd511) begin
                if (command == WRITE_ROW && arg == {14'b0, loaded_rows})
                    loaded_rows <= loaded_rows + 1'b1;
                if (command == WRITE_QUERY)
                    query_loaded <= 1'b1;
                pos <= 0;
                state <= SEND;
            end else if (load_ready) begin
                pos <= pos + 1'b1;
            end

            START: state <= WAIT_SCAN;

            WAIT_SCAN: if (done) state <= SEND;

            SEND: if (tx_ready) begin
                if (pos[6:0] == tx_crc_pos) begin
                    state <= SYNC;
                end else begin
                    crc <= (pos == 0) ? 8'h00 : crc8(crc, tx_data);
                    pos <= pos + 1'b1;
                    if (is_run_ok && pos[6:0] >= 7'd8 && pos[6:0] < 7'd88) begin
                        if (field_index == 3'd7) begin
                            field_index <= 0;
                            rank_index <= rank_index + 1'b1;
                        end else begin
                            field_index <= field_index + 1'b1;
                        end
                    end
                end
            end

            default: state <= SYNC;
        endcase
    end
endmodule
