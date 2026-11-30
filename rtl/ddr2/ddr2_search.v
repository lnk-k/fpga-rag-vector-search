`timescale 1ns/1ps
// DDR2-backed variable-row (up to 131,072 x 512 INT8) vector search top level.
// Default: LANES=16 (128-bit/cycle), UART 1,500,000 baud (TICKS=50 at 75 MHz ui_clk).
module ddr2_search #(parameter LANES = 16, parameter TICKS = 50, parameter USE_DSP = 0) (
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

    wire clk, rst, calibrated, cmd_ready, data_ready, read_valid;
    wire [127:0] read_data, write_data;
    wire [26:0] addr;
    wire wr, rd;
    wire eoc, drdy;
    wire [15:0] adc_data;
    reg [11:0] temperature = 12'h977;
    // Continuously sample the on-chip temperature channel for MIG compensation.
    XADC #(.INIT_41(16'h3000), .INIT_42(16'h0800)) sensor (
        .DCLK(clk), .RESET(rst), .DADDR(7'h00), .DEN(eoc), .DWE(1'b0),
        .DI(16'b0), .DO(adc_data), .DRDY(drdy), .EOC(eoc), .CONVST(1'b0),
        .CONVSTCLK(1'b0), .VAUXP(16'b0), .VAUXN(16'b0), .VP(1'b0), .VN(1'b0));
    always @(posedge clk) if (drdy) temperature <= adc_data[15:4];

    ddr memory (.device_temp_i(temperature), .sys_clk_i(clk200), .sys_rst(locked && reset_n),
        .ui_clk(clk), .ui_clk_sync_rst(rst), .init_calib_complete(calibrated),
        .ddr2_dq(ddr2_dq), .ddr2_dqs_n(ddr2_dqs_n), .ddr2_dqs_p(ddr2_dqs_p),
        .ddr2_addr(ddr2_addr), .ddr2_ba(ddr2_ba), .ddr2_ras_n(ddr2_ras_n),
        .ddr2_cas_n(ddr2_cas_n), .ddr2_we_n(ddr2_we_n), .ddr2_ck_p(ddr2_ck_p),
        .ddr2_ck_n(ddr2_ck_n), .ddr2_cke(ddr2_cke), .ddr2_cs_n(ddr2_cs_n),
        .ddr2_dm(ddr2_dm), .ddr2_odt(ddr2_odt),
        .app_addr(addr), .app_cmd(rd ? 3'b001 : 3'b000),
        .app_en(wr || rd), .app_rdy(cmd_ready), .app_wdf_data(write_data),
        .app_wdf_wren(wr), .app_wdf_end(wr), .app_wdf_mask(16'b0),
        .app_wdf_rdy(data_ready), .app_rd_data(read_data), .app_rd_data_valid(read_valid),
        .app_sr_req(1'b0), .app_ref_req(1'b0), .app_zq_req(1'b0));

    wire start, row_we, query_we, load_ready, done;
    wire [17:0] num_rows;
    wire [16:0] write_row_id;
    wire [8:0]  load_col;
    wire [7:0]  load_data;
    wire [3:0]  rank_index;
    wire [31:0] ranked_id, scan_cycles, wait_cycles, read_bursts;
    wire signed [31:0] ranked_score;
    wire search_reset = rst || !calibrated;

    ddr2_protocol #(.TICKS(TICKS), .LANES(LANES)) protocol (
        .clk(clk), .rst(search_reset), .rx(uart_rx), .tx(uart_tx),
        .start(start), .row_we(row_we), .query_we(query_we), .load_ready(load_ready),
        .num_rows(num_rows), .write_row_id(write_row_id), .load_col(load_col), .load_data(load_data),
        .rank_index(rank_index), .done(done), .ranked_id(ranked_id), .ranked_score(ranked_score),
        .scan_cycles(scan_cycles), .wait_cycles(wait_cycles), .read_bursts(read_bursts)
    );

    ddr2_scan #(.LANES(LANES), .USE_DSP(USE_DSP)) scan (
        .clk(clk), .rst(search_reset), .start(start), .row_we(row_we), .query_we(query_we),
        .num_rows(num_rows), .write_row_id(write_row_id), .load_col(load_col), .load_data(load_data),
        .load_ready(load_ready), .rank_index(rank_index), .done(done),
        .ranked_id(ranked_id), .ranked_score(ranked_score),
        .scan_cycles(scan_cycles), .wait_cycles(wait_cycles), .read_bursts(read_bursts),
        .cmd_ready(cmd_ready), .data_ready(data_ready), .read_valid(read_valid),
        .read_data(read_data), .write_data(write_data), .addr(addr), .wr(wr), .rd(rd)
    );
endmodule
