`timescale 1ns / 1ps

module top_module #(
    parameter CLK = 100_000_000,
    parameter BAUD = 12_000_000
)(
    input  clk,
    input  rst_raw,
    input  rx_in,
    output tx_out
);
    wire rst;

    rst_sync U_rst (
        .clk(clk),
        .rst_in(rst_raw),
        .rst_out(rst)
    );

    cpu #(
        .CLK(CLK),
        .BAUD(BAUD)
    ) u_cpu (
        .clk(clk),
        .rst(rst),
        .rx_in(rx_in),
        .tx_out(tx_out),
        .wb_display()
    );
endmodule
