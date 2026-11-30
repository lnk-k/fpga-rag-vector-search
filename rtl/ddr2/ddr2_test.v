 `timescale 1ns/1ps
// Autonomous destructive memory test of the first 64 MiB of volatile DDR2.
module ddr2_test (
    input wire clk100, reset_n, uart_rx, output wire uart_tx,
    inout wire [15:0] ddr2_dq, inout wire [1:0] ddr2_dqs_n, ddr2_dqs_p,
    output wire [12:0] ddr2_addr, output wire [2:0] ddr2_ba,
    output wire ddr2_ras_n, ddr2_cas_n, ddr2_we_n,
    output wire [0:0] ddr2_ck_p, ddr2_ck_n, ddr2_cke, ddr2_cs_n, ddr2_odt,
    output wire [1:0] ddr2_dm
);
    wire feedback, fb_buf, clk_raw, clk200, locked;
    MMCME2_BASE #(.CLKIN1_PERIOD(10.0), .CLKFBOUT_MULT_F(10.0),
        .CLKOUT0_DIVIDE_F(5.0)) ref_gen (.CLKIN1(clk100), .RST(!reset_n),
        .PWRDWN(1'b0), .CLKFBIN(fb_buf), .CLKFBOUT(feedback),
        .CLKOUT0(clk_raw), .LOCKED(locked));
    BUFG fb (.I(feedback), .O(fb_buf));
    BUFG ref_clk (.I(clk_raw), .O(clk200));

    localparam WAIT_CAL=0, WRITE=1, READ=2, FINISHED=3;
    localparam [22:0] BURSTS=23'd4194304;
    wire clk, rst, calibrated, cmd_ready, data_ready, read_valid, read_end;
    wire [127:0] read_data;
    reg [1:0] state;
    reg [22:0] issued, returned;
    reg [31:0] read_cycles, errors;
    wire writing=state==WRITE;
    wire accept_write=writing && cmd_ready && data_ready;
    wire issue_read=state==READ && issued<BURSTS;
    function [127:0] pattern(input [22:0] index);
        reg [31:0] a;
        begin
            a={9'h135,index};
            pattern={~a,a^32'h5aa59669,a^32'h96695aa5,a};
        end
    endfunction

    wire eoc, drdy;
    wire [15:0] adc_data;
    reg [11:0] temperature = 12'h977;
    // Continuously sample the on-chip temperature channel for MIG compensation.
    XADC #(.INIT_41(16'h3000), .INIT_42(16'h0800)) sensor (
        .DCLK(clk), .RESET(rst), .DADDR(7'h00), .DEN(eoc), .DWE(1'b0),
        .DI(16'b0), .DO(adc_data), .DRDY(drdy), .EOC(eoc), .CONVST(1'b0),
        .CONVSTCLK(1'b0), .VAUXP(16'b0), .VAUXN(16'b0), .VP(1'b0), .VN(1'b0));
    always @(posedge clk) if (drdy) temperature<=adc_data[15:4];

    ddr memory (.device_temp_i(temperature),.sys_clk_i(clk200), .sys_rst(locked && reset_n),
        .ui_clk(clk), .ui_clk_sync_rst(rst), .init_calib_complete(calibrated),
        .ddr2_dq(ddr2_dq), .ddr2_dqs_n(ddr2_dqs_n), .ddr2_dqs_p(ddr2_dqs_p),
        .ddr2_addr(ddr2_addr), .ddr2_ba(ddr2_ba), .ddr2_ras_n(ddr2_ras_n),
        .ddr2_cas_n(ddr2_cas_n), .ddr2_we_n(ddr2_we_n), .ddr2_ck_p(ddr2_ck_p),
        .ddr2_ck_n(ddr2_ck_n), .ddr2_cke(ddr2_cke), .ddr2_cs_n(ddr2_cs_n),
        .ddr2_dm(ddr2_dm), .ddr2_odt(ddr2_odt),
        .app_addr({1'b0,issued,3'b000}), .app_cmd(writing ? 3'b000 : 3'b001),
        .app_en(accept_write || issue_read), .app_rdy(cmd_ready),
        .app_wdf_data(pattern(issued)), .app_wdf_wren(accept_write),
        .app_wdf_end(accept_write), .app_wdf_mask(16'b0), .app_wdf_rdy(data_ready),
        .app_rd_data(read_data), .app_rd_data_valid(read_valid), .app_rd_data_end(read_end),
        .app_sr_req(1'b0), .app_ref_req(1'b0), .app_zq_req(1'b0));

    always @(posedge clk) begin
        if (rst) begin
            state<=WAIT_CAL;
            issued<=0;
            returned<=0;
            read_cycles<=0;
            errors<=0;
        end else case (state)
            WAIT_CAL: if (calibrated) state<=WRITE;
            WRITE: if (accept_write) begin
                if (issued==BURSTS-1) begin issued<=0; state<=READ; end
                else issued<=issued+1'b1;
            end
            READ: begin
                read_cycles<=read_cycles+1'b1;
                if (issue_read && cmd_ready) issued<=issued+1'b1;
                if (read_valid) begin
                    if (read_data!=pattern(returned) || !read_end) errors<=errors+1'b1;
                    returned<=returned+1'b1;
                    if (returned==BURSTS-1) state<=FINISHED;
                end
            end
            FINISHED: state<=FINISHED;
        endcase
    end

    // '?' snapshots calibration, state, read count, mismatch count and cycles.
    wire rx_valid, tx_ready;
    wire [7:0] rx_data;
    reg [127:0] reply;
    reg [4:0] remaining;
    uart_phy #(.TICKS(651)) serial (.clk(clk),.rst(rst),.rx(uart_rx),.tx(uart_tx),
        .rx_valid(rx_valid),.rx_data(rx_data),.tx_valid(remaining!=0),
        .tx_ready(tx_ready),.tx_data(reply[7:0]));
    always @(posedge clk) begin
        if (rst) remaining<=0;
        else if (remaining==0 && rx_valid && rx_data==8'h3f) begin
            reply<={read_cycles, errors, 9'b0, returned, 7'b0, calibrated, 6'b0, state, 16'h3244};
            remaining<=16;
        end else if (remaining!=0 && tx_ready) begin
            reply<=reply>>8;
            remaining<=remaining-1'b1;
        end
    end
endmodule

