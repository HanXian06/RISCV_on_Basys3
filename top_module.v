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
    assign run_finish = (&pc_ma[11:2]);  

    // ID captures reads on the same edge that the register file commits WB.
    wire bypass_rs1_id;
    wire bypass_rs2_id;

    // MA already shifts store data into the addressed byte lanes.
    wire [3:0] ma_wr_en;
    assign ma_wr_en = store_width_ma << alu_ma[1:0];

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

module top_module (
    input  clk,
    input  rst_raw,
    input  rx_in,
    output tx_out
);
    wire [7:0] rx_data;
    wire       rx_valid;
    wire [7:0] tx_data;
    wire       tx_valid;
    wire       tx_ready;

    wire [9:0]  addr_imem;
    wire [12:0] addr_dmem;
    wire [31:0] data_mem;
    wire        wr_imem;
    wire        wr_dmem;
    wire        reset_cmd;
    wire        run_cmd;
    wire        read_req;
    wire [12:0] read_addr;
    wire [13:0] read_count;

    reg         cpu_running;
    wire        session_rst;
    wire        run_finish;
    wire        load_dmem;
    wire        dump_dmem_en;
    wire [3:0]  dump_dmem_we;
    wire [12:0] dump_dmem_addr;
    wire [31:0] dmem_read_data;

    // Hold the CPU in reset while the host preloads IMEM and DMEM.
    assign session_rst = rst | reset_cmd;

    always @(posedge clk or posedge rst) begin
        if (rst)
            cpu_running <= 1'b0;
        else if (reset_cmd)
            cpu_running <= 1'b0;
        else if (run_cmd)
            cpu_running <= 1'b1;
    end

    // DMEM port A belongs to the loader before RUN and to the dumper after RUN.
    assign load_dmem = wr_dmem && !session_rst;

    rst_sync U_rst (
        .clk(clk),
        .rst_in(rst_raw),
        .rst_out(rst)
    );

    UART_RX u_uart_rx (
        .clk(clk),
        .rst(rst),
        .rx_in(rx_in),
        .rx_data(rx_data),
        .rx_valid(rx_valid)
    );

    packup_rx u_packup_rx (
        .clk(clk),
        .rst(rst),
        .rx_valid(rx_valid),
        .data(rx_data),
        .addr_imem(addr_imem),
        .addr_dmem(addr_dmem),
        .data_mem(data_mem),
        .wr_imem(wr_imem),
        .wr_dmem(wr_dmem),
        .reset_cmd(reset_cmd),
        .run_cmd(run_cmd),
        .read_req(read_req),
        .read_addr(read_addr),
        .read_count(read_count)
    );

    cpu u_cpu (
        .clk(clk),
        .rst(session_rst || !cpu_running),
        .imem_we(!session_rst && !cpu_running && wr_imem),
        .imem_write_addr(addr_imem),
        .imem_write_data(data_mem),
        .dmem_en(cpu_running ? dump_dmem_en : load_dmem),
        .dmem_we(cpu_running ? dump_dmem_we : {4{load_dmem}}),
        .dmem_addr(cpu_running ? dump_dmem_addr : addr_dmem),
        .dmem_write_data(data_mem),
        .dmem_read_data(dmem_read_data),
        .run_finish(run_finish)
    );

    packup_tx u_packup_tx (
        .clk(clk),
        .rst(session_rst),
        .run_finish(cpu_running && run_finish),
        .dmem_read_data(dmem_read_data),
        .read_req(read_req),
        .read_addr(read_addr),
        .read_count(read_count),
        .dmem_en(dump_dmem_en),
        .dmem_we(dump_dmem_we),
        .dmem_addr(dump_dmem_addr),
        .tx_data(tx_data),
        .tx_valid(tx_valid),
        .tx_ready(tx_ready)
    );

    UART_TX u_uart_tx (
        .clk(clk),
        .rst(rst),
        .tx_data(tx_data),
        .tx_valid(tx_valid),
        .tx_ready(tx_ready),
        .tx_out(tx_out)
    );
endmodule
