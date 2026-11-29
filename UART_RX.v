`timescale 1ns / 1ps
//////////////////////////////////////////////////////////////////////////////////
// Company: 
// Engineer: 
// 
// Create Date: 2026/11/28 19:59:37
// Design Name: 
// Module Name: UART_RX
// Project Name: 
// Target Devices: 
// Tool Versions: 
// Description: 
// 
// Dependencies: 
// 
// Revision:
// Revision 0.01 - File Created
// Additional Comments:
// 
//////////////////////////////////////////////////////////////////////////////////


module UART_RX #(
    parameter CLK = 100_000_000,                // 默认时钟100MHz
    parameter BAUD = 1_000_000                  // 默认波特率为1M
)(
    input clk,
    input rst,
    input rx_in,                                // 每次的输入（1bit）
    output reg [7:0] rx_data,                   // 输出UART读取的数据（1Byte）
    output reg rx_valid                         // 本次读取数据有效
    );

    localparam COUNT_PER_BIT = CLK / BAUD;      // 一次完整的计数
    localparam COUNT_HALF = COUNT_PER_BIT / 2;  // 半次完整的计数（用于采集信号中段而非边沿）

    // 由于UART发送端与FPGA不共用时钟，只能通过BAUD率约定，但发送端可以在任意时钟沿之间发送，接收端需要重新确定采样时机
    // 未精准采集到rx信号，需要对输入信号先打2拍消除亚稳态，再通过半次计数采集rx的中间，防止采样位置偏移导致采样错误

    localparam IDLE = 2'b00, START = 2'b01, DATA = 2'b10, STOP = 2'b11;

    reg [1:0] state, next_state;
    reg rx_temp, rx;

    reg [15:0] clk_cnt;
    reg [3:0] bit_cnt;
    reg [7:0] data;

    always @(posedge clk or posedge rst) begin  // 打两拍消除亚稳态
        if (rst) begin
            rx_temp <= 1'b1;
            rx <= 1'b1;
        end
        else begin
            rx_temp <= rx_in;
            rx <= rx_temp;
        end
    end

    always @(*) begin
        case (state)
            IDLE: begin                         // 起始位为0
                next_state = rx ? IDLE : START;
            end
            START: begin                        // 准备开始时，先读到当前信号的中段，再次判断是否是启动信号（此时若rx已为1，则认为是短脉冲过滤，防止误启动）
                if (clk_cnt == COUNT_HALF - 1) begin
                    next_state = rx ? IDLE : DATA;
                end
                else next_state = START;
            end
            DATA: begin                         // 每次完整计数，保证采到准确信号，采集一整个Byte
                if (clk_cnt == COUNT_PER_BIT - 1 && bit_cnt == 4'd7) begin
                    next_state = STOP;
                end
                else next_state = DATA;
            end
            STOP: begin                         // 再计数一整个周期，用于采集终止信号1；但终止信号是否为1只影响rx_valid，不影响进入IDLE状态
                if (clk_cnt == COUNT_PER_BIT - 1) begin
                    next_state = IDLE;
                end
                else next_state = STOP;
            end
            default: next_state = IDLE;
        endcase
    end

    always @(posedge clk or posedge rst) begin
        if (rst) begin
            state <= IDLE;
        end
        else begin
            state <= next_state;
        end
    end

    always @(posedge clk or posedge rst) begin
        if (rst) begin
            clk_cnt <= 16'd0;                   // 采集周期计数器
            bit_cnt <= 4'd0;                    // bit计数器
            data <= 8'd0;
            rx_data <= 8'd0;
            rx_valid <= 1'd0;
        end
        else begin
            rx_valid <= 1'b0;                   // 默认rx_valid为0

            case (state)
                IDLE: begin
                    clk_cnt <= 16'd0;
                    bit_cnt <= 4'd0;
                end
                START: begin
                    if (clk_cnt == COUNT_HALF - 1) clk_cnt <= 16'd0;
                    else clk_cnt <= clk_cnt + 1'b1;
                end
                DATA: begin
                    if (clk_cnt == COUNT_PER_BIT - 1) begin
                        clk_cnt <= 16'd0;
                        bit_cnt <= bit_cnt + 1'b1;
                        data <= {rx, data[7:1]};// 移位寄存器保存Byte，注意UART是LSB输入，所以需要右移
                    end
                    else begin
                        clk_cnt <= clk_cnt + 1'b1;
                    end
                end
                STOP: begin
                    if (clk_cnt == COUNT_PER_BIT - 1) begin
                        clk_cnt <= 16'd0;
                        if (rx == 1'b1) begin   // 终止信号判定本次输入是否有效
                            rx_data <= data;
                            rx_valid <= 1'b1;
                        end
                    end
                    else begin
                        clk_cnt <= clk_cnt + 1'b1;
                    end
                end
            endcase
        end
    end
endmodule