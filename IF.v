`timescale 1ns / 1ps
//////////////////////////////////////////////////////////////////////////////////
// Company: 
// Engineer: 
// 
// Create Date: 2026/11/25 15:02:28
// Design Name: 
// Module Name: IF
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


module IF(
    input clk,
    input rst,
    // IF输入信号
    input [31:0] ALU_shortcut,      // 捷径加载输入
    //进入操作系统和退出操作系统需要的地址
    input [31:0] goto_ker_mtvec,    //进入中断处理函数的入口
    input [31:0] back_program_mepc, //返回原函数的地址
    // 组合逻辑控制信号
    input [1:0] pc_choose,          // PC选择信号
    input pc_stop,                  // pc暂停信号,启用后pc不更新,用于处理某些冒险
    //暂停时外部 MEM 的取指端口也需要保持原输出，否则可能出现 PC 已经停住，指令却被覆盖的情况????????????????????????????
    input NOP_call,                 // NOP信号，拉高则本周期Inst输出NOP，等价于清空当前指令输出
    //与mem相关的输入输出
    output reg [31:0] pc_reg,       //完整的虚拟地址的输出
    input [31:0] mem_read_result,   //从mem直接读取的结果(已经延时了一个周期)还需要再bubble处理
    // IF输出信号   
    output reg [31:0] pc_ID,        // IF -> ID 流水线寄存器
    output [31:0] inst_ID           // IF -> ID 流水线寄存器
    );

    //目前pc总共可能有5种变化:正常执行(pc+4),普通跳转(结果来自ALU),暂停(用于处理一些冒险)
    //进入中断处理函数(mtvec),操作系统执行结束后回到普通进程(mepc)
    //采用这样的编码:1bit专门用来暂停,剩下的两个控制位,[1:0]中,[1]表示是否是后两种
    //也就是编码是:000,001,1xx(正常是100),010,011

    always@(posedge clk or posedge rst)begin
        if(rst)begin
            pc_reg <=32'b0;
        end
        else begin
        if(pc_stop)
            pc_reg <= pc_reg;
        else begin
            case(pc_choose)
            2'b00:pc_reg <= pc_reg + 3'b100;
            2'b01:pc_reg <= {ALU_shortcut[31:1],1'b0};
            2'b10:pc_reg <= goto_ker_mtvec;
            2'b11:pc_reg <= back_program_mepc;
            endcase
        end
        end
    end

    always @(posedge clk or posedge rst) begin
        if(rst)
            pc_ID <= 32'd0;
        else if(!pc_stop)
            pc_ID <= pc_reg;
    end

    localparam NOP = 32'h0000_0013; // addi x0 x0 0，用于清空当前指令
    reg NOP_reg;
    // 更新NOP_reg（时序更新防止NOP_call拉低后，inst_ID读取inst_temp的无效值；NOP_reg同步更新
    always @(posedge clk or posedge rst) begin
        if (rst) begin
            NOP_reg <= 1'b1;
        end
        else if (NOP_call) begin    // else-if能确保NOP优先级高于正常IMEM读取
            NOP_reg <= 1'b1;
        end
        else if (~pc_stop) begin         // 如果没有NOP且IMEM正常读取，把NOP_reg拉低
            NOP_reg <= 1'b0;
        end
        else begin
            NOP_reg <= NOP_reg;
        end
    end

    // 由于IMEM自带打一拍，inst_ID只需考虑是否注入NOP，或者直接读取IMEM的结果
    assign inst_ID = NOP_reg ? NOP : mem_read_result;

endmodule
