 `timescale 1ns/1ps
module nexys_uart_search(input wire clk100, reset_n, uart_rx, output wire uart_tx);
    reg [1:0] divider = 0;
    always @(posedge clk100) divider <= divider + 1'b1;
    wire clk;
    BUFG scan_clock (.I(divider[1]), .O(clk));
    (* ASYNC_REG="TRUE" *) reg [2:0] reset_sync = 7;
    always @(posedge clk or negedge reset_n)
        if (!reset_n) reset_sync <= 7;
        else reset_sync <= {reset_sync[1:0],1'b0};
    uart_search search (.clk(clk),.rst(reset_sync[2]),.rx(uart_rx),.tx(uart_tx));
endmodule
