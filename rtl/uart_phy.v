 `timescale 1ns/1ps
module uart_phy #(parameter TICKS=217)(
    input wire clk, rst, rx,
    output reg rx_valid, output reg [7:0] rx_data,
    input wire tx_valid, input wire [7:0] tx_data,
    output wire tx_ready, tx
);
    (* ASYNC_REG="TRUE" *) reg [1:0] sync_rx = 3;
    always @(posedge clk) sync_rx <= {sync_rx[0],rx};
    reg [3:0] rx_bit;
    reg [15:0] rx_timer;
    reg [7:0] shift_rx;
    always @(posedge clk) begin
        rx_valid <= 0;
        if (rst) rx_bit <= 0;
        else if (rx_bit == 0) begin
            if (!sync_rx[1]) begin
                rx_bit <= 1;
                rx_timer <= TICKS/2-1;
            end
        end else if (rx_timer != 0) rx_timer <= rx_timer-1'b1;
        else begin
            rx_timer <= TICKS-1;
            rx_bit <= rx_bit+1'b1;
            if (rx_bit==1 && sync_rx[1]) rx_bit <= 0;
            if (rx_bit>=2 && rx_bit<=9) shift_rx <= {sync_rx[1],shift_rx[7:1]};
            if (rx_bit==10) begin
                rx_data <= shift_rx;
                rx_valid <= sync_rx[1];
                rx_bit <= 0;
            end
        end
    end

    reg [9:0] shift_tx;
    reg [3:0] bits_left;
    reg [15:0] tx_timer;
    assign tx_ready = bits_left==0;
    assign tx = tx_ready ? 1'b1 : shift_tx[0];
    always @(posedge clk) begin
        if (rst) bits_left <= 0;
        else if (tx_ready) begin
            if (tx_valid) begin
                shift_tx <= {1'b1, tx_data, 1'b0};
                bits_left <= 10;
                tx_timer <= TICKS-1;
            end
        end else if (tx_timer!=0) tx_timer <= tx_timer-1'b1;
        else begin
            shift_tx <= {1'b1,shift_tx[9:1]};
            bits_left <= bits_left-1'b1;
            tx_timer <= TICKS-1;
        end
    end
endmodule
