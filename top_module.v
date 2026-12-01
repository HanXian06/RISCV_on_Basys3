`timescale 1ns / 1ps

module cpu (
    input         clk,
    input         rst,
    input         imem_we,
    input  [9:0]  imem_write_addr,
    input  [31:0] imem_write_data,
    input         dmem_en,
    input  [3:0]  dmem_we,
    input  [12:0] dmem_addr,
    input  [31:0] dmem_write_data,
    output [31:0] dmem_read_data
);
    wire [31:0] pc_id, inst_id;
    wire [31:0] pc_ex, inst_ex, rs1_ex, rs2_ex;
    wire [31:0] pc_ma, inst_ma, alu_ma, rs2_ma;
    wire [31:0] inst_wb, data_wb;

    wire pc_stop, redirect_ex, branch_equal, branch_less;
    wire [31:0] alu_result_ex;
    wire reg_write_wb, read_x0_id, load_bypass_rs1_id, load_bypass_rs2_id;
    wire branch_unsigned_ex, alu_b_use_imm_ex;
    wire [1:0] alu_a_sel_ex, alu_b_fwd_sel_ex, writeback_sel_ma;
    wire [4:0] imm_sel_ex;
    wire [9:0] alu_sel_ex;
    wire [3:0] store_width_ma;
    wire [2:0] load_funct3_ma;

    wire [4:0] rd_wb = inst_wb[11:7];
    wire writeback_en = !rst && reg_write_wb && (rd_wb != 5'd0);

    // ID captures reads on the same edge that the register file commits WB.
    wire wb_nonload = (inst_wb[6:0] != 7'b0000011);
    wire id_uses_rs1 = !inst_id[2] || (!inst_id[3] && inst_id[6]);
    wire id_uses_rs2 = !inst_id[2] && inst_id[5];
    wire bypass_rs1_id = writeback_en &&
        (load_bypass_rs1_id || (wb_nonload && id_uses_rs1 && rd_wb == inst_id[19:15]));
    wire bypass_rs2_id = writeback_en &&
        (load_bypass_rs2_id || (wb_nonload && id_uses_rs2 && rd_wb == inst_id[24:20]));

    // MA ALU results and jump link values are ready before WB. Loads use WB.
    wire [31:0] ma_forward_data = (writeback_sel_ma == 2'b10) ? pc_ma + 32'd4 : alu_ma;
    wire [4:0] rd_ma = inst_ma[11:7];
    wire ma_forward_valid = (rd_ma != 5'd0) &&
        ((inst_ma[6:0] == 7'b0110011) || (inst_ma[6:0] == 7'b0010011) ||
         (inst_ma[6:0] == 7'b0110111) || (inst_ma[6:0] == 7'b0010111) ||
         (inst_ma[6:0] == 7'b1101111) || (inst_ma[6:0] == 7'b1100111));

    // BranchCamp reads the EX input ports, while the ALU uses PC and the offset.
    wire branch_ex = (inst_ex[6:0] == 7'b1100011);
    wire branch_rs1_from_ma = branch_ex && ma_forward_valid && (rd_ma == inst_ex[19:15]);
    wire branch_rs1_from_wb = branch_ex && writeback_en && (rd_wb == inst_ex[19:15]);
    wire [31:0] ex_data_a = branch_rs1_from_ma ? ma_forward_data :
                            branch_rs1_from_wb ? data_wb : rs1_ex;
    wire [31:0] ex_data_b = (branch_ex && alu_b_fwd_sel_ex == 2'b10) ? ma_forward_data :
                            (branch_ex && alu_b_fwd_sel_ex == 2'b11) ? data_wb : rs2_ex;

    // MA already shifts store data into the addressed byte lanes.
    wire [3:0] dmem_write_mask = rst ? 4'b0000 : (store_width_ma << alu_ma[1:0]);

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
        .adv_load_a_sel(load_bypass_rs1_id),
        .adv_load_b_sel(load_bypass_rs2_id),
        .com_sig(branch_unsigned_ex),
        .dataa_address_adv1_adv2_sel(alu_a_sel_ex),
        .datab_adv1_adv2_sel(alu_b_fwd_sel_ex),
        .datab_imm_sel(alu_b_use_imm_ex),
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
        .writeback_en(writeback_en),
        .x0_call(read_x0_id),
        .pc_EX(pc_ex),
        .rs1_EX(rs1_ex),
        .rs2_EX(rs2_ex),
        .inst_EX()
    );

    EX u_ex (
        .clk(clk),
        .rst(rst),
        .Data_A(ex_data_a),
        .Data_B_EX(ex_data_b),
        .Data_MEM(data_wb),
        .PC_EX(pc_ex),
        .inst(inst_ex[31:7]),
        .sel_ImmGen_EX(imm_sel_ex),
        .BrUn_EX(branch_unsigned_ex),
        .sel_A_EX(alu_a_sel_ex),
        .sel_B_EX(alu_b_fwd_sel_ex),
        .datab_imm_sel(alu_b_use_imm_ex),
        .sel_ALU_EX(alu_sel_ex),
        .ALU_in(ma_forward_data),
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
        .write_in_mode(dmem_write_mask),
        .load_funct3(load_funct3_ma),
        .A_write_in_mode(dmem_we),
        .A_data_in(dmem_write_data),
        .A_addr(dmem_addr),
        .ena(dmem_en),
        .A_data_out(dmem_read_data),
        .data_WB(data_wb),
        .inst_WB()
    );
endmodule
