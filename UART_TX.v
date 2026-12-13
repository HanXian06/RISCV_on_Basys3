`timescale 1ns / 1ps
//////////////////////////////////////////////////////////////////////////////////
// Company: 
// Engineer: 
// 
// Create Date: 2026/11/28 20:05:03
// Design Name: 
// Module Name: UART_TX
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


module UART_TX #(
    parameter CLK = 100_000_000,                // 默认时钟100MHz
    parameter BAUD = 1_000_000                  // 默认波特率为1M
)(
    input clk,
    input rst,                                  
    input [7:0] tx_data,                        // 待发送的数据（1Byte）
    input tx_valid,                             // 当前输入数据有效
    output tx_ready,                            // 可以接收新数据
    output reg tx_out                           // UART串行输出
    );

    localparam COUNT_PER_BIT = CLK / BAUD;      // 每一位保持的时钟周期数
    localparam IDLE = 2'b00, START = 2'b01, DATA = 2'b10, STOP = 2'b11;

    reg [1:0] state, next_state;
    reg [15:0] clk_cnt;
    reg [3:0] bit_cnt;
    reg [7:0] data;

    // 仅在tx_valid和tx_ready同时为1的上升沿接收数据，发送期间不接收新数据
    assign tx_ready = ~rst & (state == IDLE);

    always @(*) begin
        case (state)
            IDLE: begin
                next_state = tx_valid ? START : IDLE;
            end                                 
            START: begin                        // 起始位保持完整的一位时间
                if (clk_cnt == COUNT_PER_BIT - 1) next_state = DATA;
                else next_state = START;
            end
            DATA: begin                         // 发送完进入停止位
                if (clk_cnt == COUNT_PER_BIT - 1 && bit_cnt == 4'd7) begin
                    next_state = STOP;
                end
                else next_state = DATA;
            end
            STOP: begin                         // 停止位发送完成，重新接收数据
                if (clk_cnt == COUNT_PER_BIT - 1) next_state = IDLE;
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
            clk_cnt <= 16'd0;
            bit_cnt <= 4'd0;
            data <= 8'd0;                       
            tx_out <= 1'b1;                     // UART空闲时为高电平
        end
        else begin
            case (state)
                IDLE: begin
                    clk_cnt <= 16'd0;
                    bit_cnt <= 4'd0;
                    tx_out <= 1'b1;
                    if (tx_valid) begin
                        data <= tx_data;        // 先保存整个Byte，之后不受tx_data变化影响
                        tx_out <= 1'b0;         // 接收数据的同时开始发送起始位
                    end
                end
                START: begin
                    if (clk_cnt == COUNT_PER_BIT - 1) begin
                        clk_cnt <= 16'd0;
                        tx_out <= data[0];      // 起始位结束，开始发送最低位
                        data <= {1'b0, data[7:1]};
                    end
                    else clk_cnt <= clk_cnt + 1'b1;
                end
                DATA: begin
                    if (clk_cnt == COUNT_PER_BIT - 1) begin
                        clk_cnt <= 16'd0;
                        bit_cnt <= bit_cnt + 1'b1;
                        if (bit_cnt == 4'd7) begin
                            tx_out <= 1'b1;     // 8位数据发送完成，开始发送停止位
                        end
                        else begin
                            tx_out <= data[0];  // 每次右移一位
                            data <= {1'b0, data[7:1]}; 
                        end
                    end
                    else clk_cnt <= clk_cnt + 1'b1;
                end
                STOP: begin
                    if (clk_cnt == COUNT_PER_BIT - 1) clk_cnt <= 16'd0;
                    else clk_cnt <= clk_cnt + 1'b1;
                end
            endcase
        end
    end
endmodule
