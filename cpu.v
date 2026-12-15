`timescale 1ns / 1ps
//////////////////////////////////////////////////////////////////////////////////
// Company: 
// Engineer: 
// 
// Create Date: 2026/12/09 16:15:59
// Design Name: 
// Module Name: cpu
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

module cpu (
    input         clk,
    input         rst,
    input         imem_we,
    input  [14:0]  imem_write_addr,
    input  [31:0] imem_write_data,
    input         dmem_en,
    input  [3:0]  dmem_we,
    input  [14:0] dmem_addr,
    input  [31:0] dmem_write_data,
    output [31:0] dmem_read_data,
    output run_finish
);
    wire [31:0] pc_id, inst_id;
    wire [31:0] pc_ex, inst_ex, rs1_ex, rs2_ex;
    wire [31:0] pc_ma, inst_ma, alu_ma, rs2_ma;
    wire [31:0] inst_wb, data_wb;
    wire [31:0] data_not_load;

    wire pc_stop, redirect_ex, branch_equal, branch_less;
    wire [31:0] alu_result_ex;
    wire reg_write_wb, read_x0_id, load_bypass_rs1_id, load_bypass_rs2_id;
    wire branch_unsigned_ex, alu_b_use_imm_ex, alu_a_use_pc_ex;
    wire [1:0] alu_a_sel_ex, alu_b_fwd_sel_ex, writeback_sel_ma;
    wire [4:0] imm_sel_ex;
    wire [9:0] alu_sel_ex;
    wire [3:0] store_width_ma;
    wire [2:0] load_funct3_ma;
    assign run_finish = (pc_ma == 32'h0001_FFFC);

    // ID captures reads on the same edge that the register file commits WB.
    wire bypass_rs1_id;
    wire bypass_rs2_id;

    // MA already shifts store data into the addressed byte lanes.
    wire [3:0] ma_wr_en;
    assign ma_wr_en = store_width_ma << alu_ma[1:0];

    tlb u_tlb(
    .clk(clk),
    .rst(rst),
    .vpn_ma(),
    .asid(),
    .w_r(),
    .ppn_ma(),
    .hit_ma(),
    .stop_hit_ma(),
    .vpn_pc(),
    .ppn_pc(),
    .hit_pc(),
    .miss_pc(),
    .invalid_pc(),
    .tlb_new(),
    .w_mode(),
    .tlb_old(),
    .evicted()
);

    MEM U_MEM (
        // A端口，供pc取指使用
        .clka(clk),
        .addra(A_addr),
        .dina(A_data_in),
        .douta(A_data_out),
        .ena(1'b1),
        .wea(A_write_in_mode),

        // B端口，供MA的读写操作
        .clkb(clk),
        .addrb(Addr_of_Word),                       // 按字读取（DMEM读取宽度为32bit）
        .dinb(rs2_MA << {Addr_Byte_low, 3'b000}),   // 针对S-Type：若写入为rs2_MA的低8/16位，写入的位置需通过字节偏移计算，通过左移，将低8/16位数据移至对应位置
        .doutb(data_B),                             // 注意：输出的data_B已经打了一拍（和要输出的data_WB已经在同一拍上了）
        .enb(1'b1),             // enb允许范围内的访存，若指令不访存，要求web必须为0000
        .web(write_in_mode)                         // 0000读取（不写入），0001写入最低字节，0011写入半字，1111写入完整32位
    );

    mmio U_mmio (
    .clk,
    .rst,
    .en,
    .load_store,
    .addr,
    .data_store,
    .data_load,
    .mmio_wait,
    .tlb_old,
    .tlb_new,
    .w_mode,
    .timer_en,
    .timer_clr,
    .wb_en,
    .wb_finish,
    .wb_display,//没有接收端口吧
    .wb_sel,
    .wb_data,
    .wb_ready,
    .wb_done,
    .uart_rx_data
);

    // Hold rst while preloading the memories through their external ports.
    IF u_if (
        .clk(clk),
        .rst(rst),
        .ALU_shortcut(alu_result_ex),
        .load_control(redirect_ex),
        .stop_call(pc_stop),
        .NOP_call(1'b0),
        .wea(imem_we),
        .write_inst(imem_write_data),
        .write_addr(imem_write_addr),
        .pc_ID(pc_id),
        .inst_ID(inst_id)
    );

    // The decoder owns the instruction registers and injects the EX bubbles.
    decoder u_decoder (
        .clk(clk),
        .reset(rst),
        .brench_com_equ(branch_equal),
        .brench_com_sma(branch_less),
        .inst_id(inst_id),
        .inst_ex(inst_ex),
        .inst_ma(inst_ma),
        .inst_wb(inst_wb),
        .adv_address_sel(redirect_ex),
        .pc_stop(pc_stop),
        .data_wr_en(reg_write_wb),
        .address_a_sel(read_x0_id),
        .adv_load_a_sel(bypass_rs1_id),
        .adv_load_b_sel(bypass_rs2_id),
        .com_sig(branch_unsigned_ex),
        .dataa_adv1_adv2_sel(alu_a_sel_ex),
        .datab_adv1_adv2_sel(alu_b_fwd_sel_ex),
        .datab_imm_sel(alu_b_use_imm_ex),
        .dataa_address_sel(alu_a_use_pc_ex),
        .imm_sort(imm_sel_ex),
        .alu_sort(alu_sel_ex),
        .wr_en(store_width_ma),
        .datard_dataca_address(writeback_sel_ma),
        .load_lenth(load_funct3_ma)
    );

    ID u_id (
        .clk(clk),
        .rst(rst),
        .inst_ID(inst_id),
        .pc_ID(pc_id),
        .inst_WB(inst_wb),
        .data_WB(data_wb),
        .shortcut_call(bypass_rs1_id || bypass_rs2_id),
        .rs1_shortcut_en(bypass_rs1_id),
        .rs2_shortcut_en(bypass_rs2_id),
        .NOP_call(1'b0),
        .writeback_en(reg_write_wb),
        .x0_call(read_x0_id),
        .pc_EX(pc_ex),
        .rs1_EX(rs1_ex),
        .rs2_EX(rs2_ex),
        .inst_EX()
    );

    EX u_ex (
        .clk(clk),
        .rst(rst),
        .Data_A(rs1_ex),
        .Data_B_EX(rs2_ex),
        .Data_MEM(data_not_load),
        .PC_EX(pc_ex),
        .inst(inst_ex[31:7]),
        .sel_ImmGen_EX(imm_sel_ex),
        .BrUn_EX(branch_unsigned_ex),
        .sel_A_EX(alu_a_sel_ex),
        .sel_B_EX(alu_b_fwd_sel_ex),
        .datab_imm_sel(alu_b_use_imm_ex),
        .dataa_pc_sel(alu_a_use_pc_ex),
        .sel_ALU_EX(alu_sel_ex),
        .BrEq(branch_equal),
        .BrLT(branch_less),
        .ALU_out(alu_ma),
        .ALU_out_logic(alu_result_ex),
        .Data_B_MA(rs2_ma),
        .PC_MA(pc_ma)
    );

    MA u_ma (
        .clk(clk),
        .rst(rst),
        .pc_MA(pc_ma),
        .ALU_MA(alu_ma),
        .rs2_MA(rs2_ma),
        .inst_MA(inst_ma),
        .data_sel(writeback_sel_ma),
        .write_in_mode(ma_wr_en),
        .load_funct3(load_funct3_ma),
        .A_write_in_mode(dmem_we),
        .A_data_in(dmem_write_data),
        .A_addr(dmem_addr),
        .ena(dmem_en),
        .A_data_out(dmem_read_data),
        .data_WB(data_wb),
        .data_not_load(data_not_load),
        .inst_WB()
    );
endmodule
