`timescale 1ns / 1ps

module top_module #(
    parameter CLK = 50_000_000,
    parameter BAUD = 1_000_000
)(
    input  clk_raw,
    input  rst_raw,
    input  rx_in,
    output [7:0] led,
    output tx_out
);
    wire rst;

    wire clk;
    wire clk_locked;

    clk_generator U_clk (
        .clk_in1(clk_raw),
        .reset(rst_raw),
        .clk_out1(clk),
        .locked(clk_locked)
    );

    rst_sync U_rst (
        .clk(clk),
        .rst_in(rst_raw | ~clk_locked),
        .rst_out(rst)
    );

    assign led[0] = rst_raw;
    assign led[1] = clk_locked && !rst;
    cpu #(
        .CLK(CLK),
        .BAUD(BAUD)
    ) u_cpu (
        .clk(clk),
        .rst(rst),
        .rx_in(rx_in),
        .tx_out(tx_out),
        .boot_log(led[7:2]),
        .wb_display()
    );
endmodule
