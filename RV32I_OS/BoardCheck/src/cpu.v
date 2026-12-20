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

module cpu #(
    parameter CLK = 50_000_000,
    parameter BAUD = 10_000_000
)(
    input  clk,
    input  rst,
    input  rx_in,
    output tx_out,
    output reg [5:0] boot_log,
    output wb_display  // 请求用户输入，当前 Controller 没有对应入口
);
    localparam [4:0] MMIO_PAGE = 5'd31;

    // 流水线和旁路
    wire [31:0] pc_reg, pc_id, inst_id;
    wire [31:0] pc_ex, inst_ex, rs1_ex, rs2_ex, alu_result_ex;
    wire [31:0] pc_ma, inst_ma, alu_ma, rs1_ma, rs2_ma;
    wire [31:0] inst_wb, data_wb;
    wire [1:0] pc_choose;
    wire pc_stop, pc_nop_call, branch_equal, branch_less;
    wire reg_write_wb, read_x0_id, bypass_rs1_id, bypass_rs2_id;
    wire branch_unsigned_ex, alu_b_use_imm_ex, alu_a_use_pc_ex;
    wire [1:0] alu_a_sel_ex, alu_b_fwd_sel_ex, writeback_sel_ma;
    wire [4:0] imm_sel_ex;
    wire [9:0] alu_sel_ex;
    wire [3:0] store_width_ma;
    wire [2:0] load_funct3_ma;
    wire ma_mem_en, ma_mem_wr;

    // 取指和数据访存共用同一张 TLB。
    wire [4:0] asid, ppn_pc, ppn_ma;
    wire hit_pc, miss_pc, invalid_pc, hit_ma, tlb_en, tlb_wr;
    wire [2:0] stop_hit_ma;
    wire [31:0] va_ma, write_data, read_result, fetch_data, ram_data;
    wire [3:0] write_read;
    wire [31:0] tlb_old, tlb_new;
    wire [1:0] w_mode;
    wire evicted;

    // CSR、异常和中断
    wire [11:0] csr_addr;
    wire [31:0] csr_write_data, csr_read_data, mtvec, mepc;
    wire [31:0] irq_cause, trap_cause, trap_value;
    wire [1:0] csr_oprate, trap_value_sel;
    wire kernel_mode, irq_request, csr_illegal;
    wire csr_trap_enter, csr_mret_commit, csr_commit;

    // MMIO、定时器和收发器
    wire is_mmio_ma, mmio_en, mmio_load_store, mmio_wait;
    wire [31:0] mmio_data, uart_rx_data, wb_data;
    reg [31:0] mmio_data_wb;
    reg mmio_load_wb;
    wire timer_en, timer_clr, timer_up;
    wire wb_en, wb_finish, wb_ready, wb_done;
    wire [1:0] wb_sel;
    wire [3:0] command_type;
    wire irq_sys, irq_input_word, irq_input_done, irq_program_word, irq_program_done;
    wire irq_mem_addr, irq_mem_word, irq_mem_done, frame_error;

    // UART 和 Controller 之间按字节收发。
    wire [7:0] rx_data, tx_data;
    wire rx_valid, tx_valid, tx_ready;

    IF u_if (
        .clk(clk),
        .rst(rst),
        .ALU_shortcut(alu_result_ex),
        .goto_ker_mtvec(mtvec),
        .back_program_mepc(mepc),
        .pc_choose(pc_choose),
        .pc_stop(pc_stop),
        .NOP_call(pc_nop_call),
        .pc_reg(pc_reg),
        .mem_read_result(fetch_data),
        .pc_ID(pc_id),
        .inst_ID(inst_id)
    );

    // 各级指令和 bubble 统一由 decoder 管理，ID 只传递 PC 和寄存器数据。
    decoder u_decoder (
        .clk(clk),
        .reset(rst),
        .brench_com_equ(branch_equal),
        .brench_com_sma(branch_less),
        .inst_id(inst_id),
        .inst_ex(inst_ex),
        .inst_ma(inst_ma),
        .inst_wb(inst_wb),
        .pc_choose(pc_choose),
        .pc_stop(pc_stop),
        .pc_nop_call(pc_nop_call),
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
        .datard_dataca_address_csr(writeback_sel_ma),
        .load_lenth(load_funct3_ma),
        .ma_mem_en(ma_mem_en),
        .ma_mem_wr(ma_mem_wr),

        .stop_hit_ma(stop_hit_ma),
        .miss_pc(miss_pc),
        .invalid_pc(invalid_pc),
        .is_mmio_ma(is_mmio_ma),
        .mmio_wait(mmio_wait),
        .mmio_en(mmio_en),
        .mmio_load_store(mmio_load_store),

        .kernel_mode(kernel_mode),
        .irq_request(irq_request),
        .csr_illegal(csr_illegal),
        .irq_cause(irq_cause),
        .csr_trap_enter(csr_trap_enter),
        .csr_mret_commit(csr_mret_commit),
        .csr_commit(csr_commit),
        .csr_oprate(csr_oprate),
        .trap_cause(trap_cause),
        .trap_pc_sel(),  // 当前固定为 00，CSR 直接保存 pc_ma
        .trap_value_sel(trap_value_sel)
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
        .Data_MEM(data_wb),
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
        .Data_A_MA(rs1_ma),
        .Data_B_MA(rs2_ma),
        .PC_MA(pc_ma)
    );

    MA u_ma (
        .clk(clk),
        .rst(rst),
        .pc_MA(pc_ma),
        .ALU_MA(alu_ma),
        .rs1_MA(rs1_ma),
        .rs2_MA(rs2_ma),
        .inst_MA(inst_ma),
        .data_sel(writeback_sel_ma),
        .write_in_mode(store_width_ma),
        .load_funct3(load_funct3_ma),
        .mem_en(ma_mem_en),
        .mem_wr(ma_mem_wr),
        .tlb_en(tlb_en),
        .tlb_wr(tlb_wr),
        .vpn_ma(va_ma),
        .write_read(write_read),
        .write_data(write_data),
        .read_result(read_result),
        .csr_addr(csr_addr),
        .csr_write_data(csr_write_data),
        .csr_read_data(csr_read_data),
        .data_WB(data_wb)
    );

    tlb u_tlb (
        .clk(clk),
        .rst(rst),
        .asid(asid),
        .en_ma(tlb_en),
        .vpn_ma(va_ma[31:12]),
        .w_r(tlb_wr),
        .ppn_ma(ppn_ma),
        .hit_ma(hit_ma),
        .stop_hit_ma(stop_hit_ma),
        .vpn_pc(pc_reg[31:12]),
        .ppn_pc(ppn_pc),
        .hit_pc(hit_pc),
        .miss_pc(miss_pc),
        .invalid_pc(invalid_pc),
        .tlb_new(tlb_new),
        .w_mode(w_mode),
        .tlb_old(tlb_old),
        .evicted(evicted)
    );

    // 先查 TLB，再用物理页号选择 RAM 或 MMIO。页内偏移不变。
    assign is_mmio_ma = hit_ma && (ppn_ma == MMIO_PAGE);
    wire ram_en = hit_ma && !is_mmio_ma && !csr_trap_enter;
    wire [14:0] ram_addr = {ppn_ma, va_ma[11:2]};
    wire [3:0] ram_we = write_read << va_ma[1:0];
    wire [31:0] ram_din = write_data << {va_ma[1:0], 3'b000};

    // A 口只取指。暂停时关闭 ena，保持 MEM 原来的指令输出。
    // B 口只供 MA 读写，页内低两位选择字节。
    MEM U_MEM (
        .clka(clk),
        .ena(!rst && hit_pc && !pc_stop),
        .wea(4'b0000),
        .addra({ppn_pc, pc_reg[11:2]}),
        .dina(32'd0),
        .douta(fetch_data),
        .clkb(clk),
        .enb(ram_en),
        .web(ram_we),
        .addrb(ram_addr),
        .dinb(ram_din),
        .doutb(ram_data)
    );

    // MEM 同步读，MMIO 组合读。把 MMIO 结果和选择信号一起延迟到 WB。
    always @(posedge clk or posedge rst) begin
        if (rst) begin
            mmio_load_wb <= 1'b0;
            mmio_data_wb <= 32'd0;
        end else begin
            mmio_load_wb <= mmio_load_store;
            mmio_data_wb <= mmio_data;
        end
    end
    assign read_result = mmio_load_wb ? mmio_data_wb : ram_data;

    mmio U_mmio (
        .clk(clk),
        .rst(rst),
        .en(mmio_en),
        .load_store(mmio_load_store),
        .addr({2'b00, va_ma[11:2]}),  // 页内字编号，例如字节偏移 0x404 对应 0x101
        .data_store(write_data),
        .data_load(mmio_data),
        .mmio_wait(mmio_wait),
        .tlb_old(tlb_old),
        .tlb_new(tlb_new),
        .w_mode(w_mode),
        .timer_en(timer_en),
        .timer_clr(timer_clr),
        .wb_en(wb_en),
        .wb_finish(wb_finish),
        .wb_display(wb_display),
        .wb_sel(wb_sel),
        .wb_data(wb_data),
        .wb_ready(wb_ready),
        .wb_done(wb_done),
        .uart_rx_data(uart_rx_data)
    );

    timer u_timer (
        .clk(clk),
        .rst(rst),
        .en(timer_en),
        .clr(timer_clr),
        .timer_up(timer_up)
    );

    UART_RX #(
        .CLK(CLK),
        .BAUD(BAUD)
    ) u_uart_rx (
        .clk(clk),
        .rst(rst),
        .rx_in(rx_in),
        .rx_data(rx_data),
        .rx_valid(rx_valid)
    );

    Controller u_controller (
        .clk(clk),
        .rst(rst),
        .data_in(rx_data),
        .data_valid(rx_valid),
        .location(),
        .command_type(command_type),
        .data_out(uart_rx_data),
        .irq_sys(irq_sys),
        .irq_input_word(irq_input_word),
        .irq_input_done(irq_input_done),
        .irq_program_word(irq_program_word),
        .irq_program_done(irq_program_done),
        .irq_mem_addr(irq_mem_addr),
        .irq_mem_word(irq_mem_word),
        .irq_mem_done(irq_mem_done),
        .frame_error(frame_error),
        .writeback_en(wb_en),
        .writeback_finish(wb_finish),
        .writeback_sel(wb_sel),
        .writeback_data(wb_data),
        .writeback_ready(wb_ready),
        .writeback_done(wb_done),
        .tx_data(tx_data),
        .tx_valid(tx_valid),
        .tx_ready(tx_ready)
    );

    UART_TX #(
        .CLK(CLK),
        .BAUD(BAUD)
    ) u_uart_tx (
        .clk(clk),
        .rst(rst),
        .tx_data(tx_data),
        .tx_valid(tx_valid),
        .tx_ready(tx_ready),
        .tx_out(tx_out)
    );

    // mtval 按异常类型保存出错的取指地址、访存地址或指令。
    assign trap_value = (trap_value_sel == 2'b01) ? pc_ma :
                        (trap_value_sel == 2'b10) ? va_ma :
                        (trap_value_sel == 2'b11) ? inst_ma : 32'd0;

    csr u_csr (
        .clk(clk),
        .rst(rst),
        .time_exhaust(timer_up),
        .tlb_replace(evicted),
        .input_frame_arrive(irq_input_word),
        .input_all_arrive(irq_input_done),
        .system_control_arrive(irq_sys),
        .command_type(command_type),
        .program_frame_arrive(irq_program_word),
        .program_all_arrive(irq_program_done),
        .ssd_address_arrive(irq_mem_addr),
        .ssd_frame_arrive(irq_mem_word),
        .ssd_all_arrive(irq_mem_done),
        .output_frame_send(wb_done),
        .frame_error(frame_error),
        .csr_addr(csr_addr),
        .csr_data_in(csr_write_data),
        .csr_oprate(csr_oprate),
        .csr_commit(csr_commit),
        .csr_data_out(csr_read_data),
        .csr_illegal(csr_illegal),
        .irq_request(irq_request),
        .irq_cause(irq_cause),
        .trap_enter(csr_trap_enter),
        .trap_pc(pc_ma),
        .trap_cause(trap_cause),
        .trap_value(trap_value),
        .mret_commit(csr_mret_commit),
        .mtvec_out(mtvec),
        .mepc_out(mepc),
        .tlb_asid(asid),
        .kernel_mode(kernel_mode)
    );
    // Sticky boot events until next reset. No feedback into CPU logic.
    always @(posedge clk or posedge rst) begin
        if (rst) boot_log <= 6'b0;
        else begin
            if (!tx_out) boot_log[0] <= 1'b1;
            if (rx_valid) boot_log[1] <= 1'b1;
            if (irq_mem_addr) boot_log[2] <= 1'b1;
            if (irq_mem_done) boot_log[3] <= 1'b1;
            if (wb_en && wb_ready && !wb_finish && wb_sel == 2'b00 && wb_data == 32'd2)
                boot_log[4] <= 1'b1;
            if (frame_error) boot_log[5] <= 1'b1;
        end
    end
endmodule
