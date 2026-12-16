`timescale 1ns / 1ps
//////////////////////////////////////////////////////////////////////////////////
// Company: 
// Engineer: 
// 
// Create Date: 2026/11/27 15:49:47
// Design Name: 
// Module Name: MA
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


module MA(
    input clk,
    input rst,
    // MA输入信号
    input [31:0] pc_MA,             // EX -> MA 流水线寄存器
    input [31:0] ALU_MA,            // EX -> MA 流水线寄存器
    input [31:0] rs1_MA,
    input [31:0] rs2_MA,            // EX -> MA 流水线寄存器
    input [31:0] inst_MA,           // EX -> MA 流水线寄存器
    // 组合逻辑控制信号              当前认为DMEM b端口（CPU端口）使能enb恒为1，需要保证只要非write情况下，write_in_mode信号必须为0000         
    input [1:0] data_sel,           // data数据选择器控制信号：00来自内存，01来自ALU_MA，10来自PC+4,11来自csr
    input [3:0] write_in_mode,      // 写入使能信号：0000读取（不写入），0001写入最低字节，0011写入半字，1111写入完整32位
    input [2:0] load_funct3,        // 读数时符号位扩展控制信号 
    input mem_en,                   //由decoder决定本次MA是否访存
    input mem_wr,                   //由decoder决定读写
    //与mem连接的相关信号
    output tlb_en,                  //原先设计允许自由读取与误读,但是现在引入虚拟内存,误读应被禁止
    output tlb_wr,
    output [31:0] vpn_ma,
    output [3:0] write_read,
    output [31:0] write_data,
    input [31:0] read_result,
    // 与CSR连接的相关信号,控制信号直接由top_module决定
    output [11:0] csr_addr,         // CSR寄存器地址
    output [31:0] csr_write_data,   // 写入CSR的数据
    input  [31:0] csr_read_data,    // CSR读取结果
    // MA输出信号
    output reg [31:0] data_other,
    output [31:0] data_WB           // MA -> WB 流水线寄存器
    );

    reg [2:0] load_funct3_reg;
    wire [31:0] data_extended;
    reg [1:0] addr_low_reg;
    reg sel;

    always @(posedge clk) begin
        sel <= (data_sel == 2'b00);
    end


    always @(posedge clk) begin
        addr_low_reg <= ALU_MA[1:0];
    end

    assign tlb_en = mem_en;
    assign vpn_ma = ALU_MA;
    assign write_read = write_in_mode;
    assign write_data = rs2_MA;
    assign csr_addr = inst_MA[31:20];
    assign csr_write_data = rs1_MA;
    assign tlb_wr = mem_wr;

    always@(posedge clk)begin
        load_funct3_reg <= load_funct3;
    end

    load_extend U_load_extend (                     // 数据位扩展模块，按funct3解码，将访存读取的数据按要求扩展至32bit
        .funct3(load_funct3_reg),
        .data_in(read_result),
        .Addr_low(addr_low_reg),
        .data_extended(data_extended)
    );

    always@(posedge clk)begin
        if(data_sel[1])begin
            if(data_sel[0])
            data_other <= csr_read_data;
            else
            data_other <= pc_MA + 3'b100;
        end
        else
            data_other <= ALU_MA;
    end
    // data_extended与data_other已经对齐且打了一拍，输出data_WB只需要组合逻辑输出，不能再打一拍
    assign data_WB =sel? data_extended : data_other;

endmodule
