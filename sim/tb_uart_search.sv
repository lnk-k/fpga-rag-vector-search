 `timescale 1ns/1ps
module tb_uart_search;
    localparam TICKS=8, BIT_TIME=TICKS*10;
    reg clk=0, rst=1, rx=1;
    wire tx;
    always #5 clk=~clk;
    uart_search #(TICKS) dut (.*);
    integer fd, packet, requests, length, value, rc, i;
    reg [7:0] expected [0:55];
    task send_byte(input reg [7:0] data);
        integer bitno;
        rx=0; #(BIT_TIME);
        for (bitno=0;bitno<8;bitno=bitno+1) begin rx=data[bitno]; #(BIT_TIME); end
        rx=1; #(BIT_TIME);
    endtask
    task check_reply(input integer size);
        integer n, b;
        reg [7:0] got;
        for (n=0;n<size;n=n+1) begin
            @(negedge tx);
            #(BIT_TIME+BIT_TIME/2);
            for (b=0;b<8;b=b+1) begin got[b]=tx; #(BIT_TIME); end
            if (got!==expected[n] || tx!==1)
                $fatal(1,"packet %0d reply byte %0d: %h expected %h",packet,n,got,expected[n]);
        end
    endtask
    initial begin
        #30000000; $fatal(1,"UART timeout");
    end
    initial begin
        fd=$fopen("transactions.txt","r");
        rc=$fscanf(fd,"%d",requests);
        repeat(5) @(negedge clk);
        rst=0;
        for (packet=0;packet<requests;packet=packet+1) begin
            rc=$fscanf(fd,"%d",length);
            for (i=0;i<length;i=i+1) begin
                rc=$fscanf(fd,"%h",value);
                expected[i]=value;
            end
            fork
                check_reply(length);
                begin
                    for (integer k=0;k<69;k=k+1) begin
                        rc=$fscanf(fd,"%h",value);
                        send_byte(value[7:0]);
                    end
                end
            join
            #(BIT_TIME*2);
        end
        $display("PASS: serial frames and StoryCut Top-10");
        $finish;
    end
endmodule
