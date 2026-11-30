 `timescale 1ns/1ps
// Request: A5 command block_lo block_hi payload[64] CRC8.
// Response: 5A command block_lo block_hi status [10 * (id8, score32le)] CRC8.
// CRC-8/ATM covers everything after the sync byte, excluding the CRC itself.
module uart_search #(parameter TICKS=217)(
    input wire clk, rst, rx, output wire tx
);
    wire start, row_we, query_we, done;
    wire [13:0] load_addr;
    wire [7:0] load_data;
    wire [3:0] rank_index;
    wire [31:0] ranked_id;
    wire signed [31:0] ranked_score;
    uart_search_protocol #(TICKS) protocol (.clk(clk),.rst(rst),.rx(rx),.tx(tx),
        .start(start),.row_we(row_we),.query_we(query_we),.load_ready(1'b1),
        .load_addr(load_addr),.load_data(load_data),.rank_index(rank_index),
        .done(done),.ranked_id(ranked_id),.ranked_score(ranked_score));
    bram_search engine (.clk(clk),.rst(rst),.start(start),.row_we(row_we),.query_we(query_we),
        .load_addr(load_addr),.load_data(load_data),.rank_index(rank_index),.done(done),
        .busy(),.rank_valid(),.ranked_id(ranked_id),.ranked_score(ranked_score));
endmodule

module uart_search_protocol #(parameter TICKS=217)(
    input wire clk,rst,rx, output wire tx,
    output wire start,row_we,query_we, input wire load_ready,
    output wire [13:0] load_addr, output wire [7:0] load_data,
    output reg [3:0] rank_index, input wire done,
    input wire [31:0] ranked_id, input wire signed [31:0] ranked_score
);
    localparam BEGIN_LOAD=1, WRITE_ROW=2, WRITE_QUERY=3, RUN=4;
    localparam SYNC=0, RECEIVE=1, CHECK=2, COPY=3, START=4, WAIT_SCAN=5, SEND=6;
    reg [2:0] state;
    function [7:0] crc8(input [7:0] prior, input [7:0] data);
        integer i;
        begin
            crc8=prior^data;
            for (i=0;i<8;i=i+1) crc8=(crc8<<1)^(crc8[7]?8'h07:0);
        end
    endfunction

    wire rx_valid, tx_ready;
    wire [7:0] rx_data;
    reg [7:0] tx_data;
    uart_phy #(TICKS) phy (.clk(clk),.rst(rst),.rx(rx),.tx(tx),
        .rx_valid(rx_valid),.rx_data(rx_data),.tx_valid(state==SEND),
        .tx_ready(tx_ready),.tx_data(tx_data));

    reg [7:0] command, crc, received_crc, status;
    reg [15:0] block_id;
    reg [6:0] pos;
    reg [7:0] payload [0:63];
    reg [8:0] row_blocks;
    reg [3:0] query_blocks;
    reg [2:0] field_index;
    reg [31:0] idle_ticks;
    wire results = command==RUN && status==0;
    wire [6:0] crc_pos = results ? 55 : 5;
    assign start=state==START;
    assign row_we=state==COPY && command==WRITE_ROW;
    assign query_we=state==COPY && command==WRITE_QUERY;
    assign load_addr={block_id[7:0],pos[5:0]};
    assign load_data=payload[pos[5:0]];

    always @* begin
        case (pos)
            0: tx_data=8'h5a;
            1: tx_data=command;
            2: tx_data=block_id[7:0];
            3: tx_data=block_id[15:8];
            4: tx_data=status;
            default: begin
                case (field_index)
                    0: tx_data=ranked_id[7:0];
                    1: tx_data=ranked_score[7:0];
                    2: tx_data=ranked_score[15:8];
                    3: tx_data=ranked_score[23:16];
                    default: tx_data=ranked_score[31:24];
                endcase
            end
        endcase
        if (pos==crc_pos) tx_data=crc;
    end

    always @(posedge clk) begin
        if (rst) begin
            state<=SYNC;
            row_blocks<=0;
            query_blocks<=0;
        end else case (state)
            SYNC: if (rx_valid && rx_data==8'ha5) begin
                state<=RECEIVE;
                pos<=0;
                crc<=0;
                idle_ticks<=0;
            end
            RECEIVE: if (rx_valid) begin
                idle_ticks<=0;
                pos<=pos+1'b1;
                crc<=crc8(crc,rx_data);
                case (pos)
                    0: command<=rx_data;
                    1: block_id[7:0]<=rx_data;
                    2: block_id[15:8]<=rx_data;
                    67: begin
                        received_crc<=rx_data;
                        crc<=crc;
                        state<=CHECK;
                    end
                    default: payload[pos-3]<=rx_data;
                endcase
            end else if (idle_ticks==TICKS*1024) state<=SYNC;
            else idle_ticks<=idle_ticks+1'b1;

            CHECK: begin
                pos<=0;
                rank_index<=0;
                field_index<=0;
                state<=SEND;
                status<=0;
                if (crc!=received_crc) status<=1;
                else case (command)
                    BEGIN_LOAD: begin row_blocks<=0; query_blocks<=0; end
                    WRITE_ROW: if (block_id>=256 || block_id>row_blocks) status<=2;
                               else state<=COPY;
                    WRITE_QUERY: if (block_id>=8 || (block_id!=0 && block_id>query_blocks)) status<=2;
                                 else state<=COPY;
                    RUN: if (row_blocks==256 && query_blocks==8) state<=START;
                         else status<=3;
                    default: status<=4;
                endcase
            end
            COPY: if (load_ready && pos==63) begin
                if (command==WRITE_ROW && block_id==row_blocks) row_blocks<=row_blocks+1'b1;
                if (command==WRITE_QUERY) begin
                    if (block_id==0) query_blocks<=1;
                    else if (block_id==query_blocks) query_blocks<=query_blocks+1'b1;
                end
                pos<=0;
                state<=SEND;
            end else if (load_ready) pos<=pos+1'b1;
            START: state<=WAIT_SCAN;
            WAIT_SCAN: if (done) state<=SEND;
            SEND: if (tx_ready) begin
                if (pos==crc_pos) state<=SYNC;
                else begin
                    crc<=pos==0 ? 0 : crc8(crc,tx_data);
                    pos<=pos+1'b1;
                    if (pos>=5 && field_index==4) begin
                        field_index<=0;
                        rank_index<=rank_index+1'b1;
                    end else if (pos>=5) field_index<=field_index+1'b1;
                end
            end
            default: state<=SYNC;
        endcase
    end
endmodule
