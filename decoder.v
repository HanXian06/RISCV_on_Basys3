`timescale 1ns / 1ps
//////////////////////////////////////////////////////////////////////////////////
// Company: 
// Engineer: 
// 
// Create Date: 2026/11/25 19:12:46
// Design Name: 
// Module Name: decoder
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


module decoder(
    input clk,
    input reset,
    input brench_com_equ,                       //brench compare equal;     0:unequal/equality check module is not enabled; 1:equal
    input brench_com_sma,                       //brench compare smaller;   0:rs1>=rs2/smaller check module is not enabled; 1:rs1<rs2
    input [31:0]inst_id,
    output reg [31:0] inst_ex,
    output reg [31:0] inst_ma,
    output reg [31:0] inst_wb,

    output ram_block,                           //ram block flag; 0:normal; 1:ram block

    //if level
    output [1:0] pc_choose,                     //jump target;00:pc+4;01:jump;10:goto system;11:return;
    output pc_stop,
    output pc_nop_call,
    
    //id level
    output data_wr_en,                          //reg write enable;0:disable;1:enable
    //actually data_wr_en is wb level signal
    output address_a_sel,                       //0:address from instruction; 1:address is 00000
    output adv_load_a_sel,                      //load data adventure,data a,select; 0:data a; 1:load/data adventure
    output adv_load_b_sel,                      //load data adventure,data b,select; 0:data b; 1:load/data adventure
    
    //ex level
    output com_sig,                             //compare(sign or unsign); 0:sign; 1:unsign
    output [1:0] dataa_adv1_adv2_sel,
    //data a,Level 1 data Adventure,Level 2 data Adventure,select;
    //00,01,10,11=data a,data a,Level 1 data Adventure,Level 2 data Adventure
    output [1:0] datab_adv1_adv2_sel,
    //data b,Level 1 data Adventure,Level 2 data Adventure,select;
    //00,01,10,11=data b,data b,Level 1 data Adventure,Level 2 data Adventure
    output datab_imm_sel,                       //data b,immediate value,select; 0:data b; 1: imm
    output dataa_address_sel,                   //data a,address,select; 0:data a; 1:address
    output [4:0] imm_sort,                      //immediate value sort;one hot
    //[4:0]=j,u,b,s,i
    output [9:0] alu_sort,                      //alu sort;one hot
    //[9:0]=and,or,arithmetic right shift,logical right shift,xor,compare(unsign),compare(sign),left shift,minus,add
    
    //ma level
    output [3:0] wr_en,                         //0000:read 0001:byte 0011:half word 1111:word
    output [1:0] datard_dataca_address_csr,     //data read result,data caculate result,pc+4(Instruction address),csr,select
    //00,01,10,11=data read result,data caculate result,pc+4,csr
    output [2:0] load_lenth,                    //this is load fun3
    output ma_mem_en,                           //allow ma access mem
    output ma_mem_wr,                           //mem write or read

    //TLB module
    input [2:0] stop_hit_ma,                    // MA access interrupt
    input miss_pc,                              // IF miss
    input invalid_pc,                           // IF access unvalid

    //mmio module
    input is_mmio_ma,                           //caculate address be included in MMIO
    input mmio_wait,                            //now this signal is not nessary, because cpu, don't sent countine
    output mmio_en,
    output mmio_load_store,                     //show load or store inst entry mmio

    //csr module
    input kernel_mode,                          //make sure now is system module
    input irq_request,                          //hard ware interrupt request
    input csr_illegal,                          //a illegal into csr
    input [31:0] irq_cause,                     //only figure out signal come timer
    output csr_trap_enter,
    output csr_mret_commit,
    output csr_commit,
    output [1:0] csr_oprate,
    output [31:0] trap_cause,
    output [1:0] trap_pc_sel,
    output [1:0] trap_value_sel
    );

    localparam ECALL = 32'h00000073;
    localparam MRET  = 32'h30200073;
    localparam IF_MISS      = 32'd24;
    localparam IF_INVALID   = 32'd25;
    localparam DATA_MISS    = 32'd26;
    localparam DATA_INVALID = 32'd27;
    localparam DATA_RO      = 32'd28;
    localparam [6:0] OP_R = 7'h33, OP_I = 7'h13, OP_LD = 7'h03, OP_ST = 7'h23,
    OP_B = 7'h63, OP_JAL = 7'h6f, OP_JR = 7'h67,
    OP_LUI = 7'h37, OP_AUIPC = 7'h17, OP_SYS = 7'h73;

    //make sure this is a csr inst
    function csr_insn;
        input [31:0] ins;
        begin
            csr_insn = ins[6:0] == OP_SYS && (ins[14:12] == 3'b001 || ins[14:12] == 3'b010);
        end
    endfunction

    function uses_rs1;
        input [31:0] ins;
        begin
            case (ins[6:0])
                OP_R, OP_I, OP_LD, OP_ST, OP_B, OP_JR: uses_rs1 = 1'b1;
                default: uses_rs1 = csr_insn(ins);
            endcase
        end
    endfunction

    function uses_rs2;
        input [31:0] ins;
        begin
            uses_rs2 = ins[6:0] == OP_R || ins[6:0] == OP_ST || ins[6:0] == OP_B;
        end
    endfunction

    function writes_rd;
        input [31:0] ins;
        begin
            case (ins[6:0])
                OP_R, OP_I, OP_LD, OP_LUI, OP_AUIPC, OP_JAL, OP_JR:
                    writes_rd = ins[11:7] != 0;
                default: writes_rd = csr_insn(ins) && ins[11:7] != 0;
            endcase
        end
    endfunction

    function supported;
        input [31:0] ins;
        begin
            case (ins[6:0])
                OP_R: supported = ins[31:25] == 0 || (ins[31:25] == 7'h20 &&
                                  (ins[14:12] == 0 || ins[14:12] == 5));
                OP_I: case (ins[14:12])
                    1: supported = ins[31:25] == 0;
                    5: supported = ins[31:25] == 0 || ins[31:25] == 7'h20;
                    default: supported = 1'b1;
                endcase
                OP_LD: supported = ins[14:12] <= 2 || ins[14:12] == 4 || ins[14:12] == 5;
                OP_ST: supported = ins[14:12] <= 2;
                OP_B: supported = ins[14:12] != 2 && ins[14:12] != 3;
                OP_JR: supported = ins[14:12] == 0;
                OP_LUI, OP_AUIPC, OP_JAL: supported = 1'b1;
                OP_SYS: supported = csr_insn(ins) || ins == ECALL || ins == MRET;
                default: supported = 1'b0;
            endcase
        end
    endfunction

    reg valid_id,valid_ex,valid_ma,valid_wb;
    wire id_ok,ex_ok,ma_ok;


    //if level
    reg brench_jump_flag;
    always@(*)begin
        if(inst_ex[14]) begin                   //compare smaller
            if(inst_ex[12])begin            //biger?
                if(~brench_com_sma)     //yes
                brench_jump_flag=1;
                else                    //no
                brench_jump_flag=0;
            end
            else begin                      //smaller?
                if(brench_com_sma)      //yes
                brench_jump_flag=1;
                else                    //no
                brench_jump_flag=0;
            end
        end
        else /*if(~inst_ex[14])*/begin              //compare equal
            if(inst_ex[12])begin            //unequal?
                if(~brench_com_equ)     //yes
                brench_jump_flag=1;
                else                    //no
                brench_jump_flag=0;
            end
            else begin                      //equal?
                if(brench_com_equ)      //yes
                brench_jump_flag=1;
                else                    //no
                brench_jump_flag=0;
            end
        end
    end

    wire jump_ex;

    assign jump_ex =
    (inst_ex[6:0] == 7'b1101111) ||   // JAL
    (inst_ex[6:0] == 7'b1100111) ||   // JALR
    ((inst_ex[6:0] == 7'b1100011)
    && brench_jump_flag);             // Branch

    assign pc_choose = csr_trap_enter  ? 2'b10 : (csr_mret_commit ? 2'b11 : (jump_ex ? 2'b01 :2'b00));





    //id level
    assign data_wr_en = valid_wb && writes_rd(inst_wb);
    //include r_type,i_type,u_type,j_type
    //r,i,s,b,u,j 01100,00100(00000)(11001),01000,11000,01101(00101),11011
    assign address_a_sel = (~inst_id[6])&(inst_id[5])&(inst_id[4])&(~inst_id[3])&(inst_id[2]);
    //only lui need all 0
    wire id_users1_flag = uses_rs1(inst_id);
    wire id_users2_flag = uses_rs2(inst_id);
    wire wbrd_match_idrs1;
    wire wbrd_match_idrs2;
    wire wb_userd_flag = writes_rd(inst_wb);
    
    assign wbrd_match_idrs1=(inst_wb[11:7]==inst_id[19:15])&(inst_wb[11:7]!=5'b00000);
    assign wbrd_match_idrs2=(inst_wb[11:7]==inst_id[24:20])&(inst_wb[11:7]!=5'b00000);

    assign adv_load_a_sel = wb_userd_flag&id_users1_flag&wbrd_match_idrs1;
    assign adv_load_b_sel = wb_userd_flag&id_users2_flag&wbrd_match_idrs2;




    //ex level
    wire load_flag;
    assign load_flag = (inst_ma[6:2]==5'b00000); 
    wire ma_csr;
    assign ma_csr =(inst_ma[6:0] == 7'b1110011) && ((inst_ma[14:12] == 3'b001) || (inst_ma[14:12] == 3'b010));

    assign com_sig = inst_ex[13];

    //use rd reg include 01100,00100,00000,11001,01101,00101,11011

    reg mard_match_exrs1;
    reg wbrd_match_exrs1;
    wire ex_users1_flag;
    assign ex_users1_flag = (~inst_ex[2])|((~inst_ex[3])&inst_ex[6]);

    wire pc_need_flag;
    wire adv1_dataa_flag;
    wire adv2_dataa_flag;


    reg mard_match_exrs2;
    reg wbrd_match_exrs2;
    reg ex_users2_flag;

    wire imm_need_flag;
    wire adv1_datab_flag;
    wire adv2_datab_flag;

    assign pc_need_flag = (inst_ex[6:2]==5'b11011)|((inst_ex[6:2]==5'b00101))|(inst_ex[6:2]==5'b11000);
    //11011,00101,11000 (jal, auipc, brench)
    assign adv1_dataa_flag = valid_ex && mard_match_exrs1 & ex_users1_flag;
    assign adv2_dataa_flag = valid_ex && wbrd_match_exrs1 & ex_users1_flag;
    

    assign imm_need_flag = ((inst_ex[6])|(~inst_ex[5])|(~inst_ex[4])|(inst_ex[3])|(inst_ex[2]));
    //only r type don't need imm
    assign adv1_datab_flag = mard_match_exrs2 & ex_users2_flag;
    assign adv2_datab_flag = wbrd_match_exrs2 & ex_users2_flag;
    assign dataa_address_sel = pc_need_flag;
    assign datab_imm_sel = imm_need_flag;
    assign dataa_adv1_adv2_sel = adv1_dataa_flag?10:(adv2_dataa_flag?11:01);
    assign datab_adv1_adv2_sel = adv1_datab_flag?10:(adv2_datab_flag?11:01);

    assign imm_sort = {
        (inst_ex[6:2]==5'b11011),
        ((inst_ex[6:2]==5'b01101)|(inst_ex[6:2]==5'b00101)),
        (inst_ex[6:2]==5'b11000),
        (inst_ex[6:2]==5'b01000),
        ((inst_ex[6:2]==5'b00100)|(inst_ex[6:2]==5'b00000)|(inst_ex[6:2]==5'b11001))
    };


    wire r_flag;
    wire i_flag;
    assign r_flag=(inst_ex[6:2]==5'b01100);
    assign i_flag=(inst_ex[6:2]==5'b00100);
    assign alu_sort = {
        ((r_flag|i_flag)&(inst_ex[14:12]==3'b111)),
        ((r_flag|i_flag)&(inst_ex[14:12]==3'b110)),
        ((r_flag|i_flag)&(inst_ex[14:12]==3'b101)&(inst_ex[30])),
        ((r_flag|i_flag)&(inst_ex[14:12]==3'b101)&(~inst_ex[30])),
        ((r_flag|i_flag)&(inst_ex[14:12]==3'b100)),
        ((r_flag|i_flag)&(inst_ex[14:12]==3'b011)),
        ((r_flag|i_flag)&(inst_ex[14:12]==3'b010)),
        ((r_flag|i_flag)&(inst_ex[14:12]==3'b001)),
        ((r_flag)&(inst_ex[14:12]==3'b000)&(inst_ex[30])),
        (~(|alu_sort[9:1]))
    };
    //[9:0]=and,or,arithmetic right shift,logical right shift,xor,compare(unsign),compare(sign),left shift,minus,add




    //ma
    wire storage_flag;
    wire jump_flag;
    assign storage_flag = (inst_ma[6:2]==5'b01000);
    assign jump_flag = ({inst_ma[6:4],inst_ma[2]}==4'b1101);

    wire ma_access;
    assign ma_access = ma_ok && (load_flag || storage_flag);
    assign ma_mem_en = ma_access;
    assign ma_mem_wr = ma_mem_en && storage_flag;
    assign mmio_en = ma_access && is_mmio_ma && kernel_mode && !csr_trap_enter;
    assign mmio_load_store = mmio_en && load_flag;

    assign wr_en = ma_mem_wr ? (inst_ma[13]?4'b1111:(inst_ma[12]?4'b0011:4'b0001)):4'b0000;

    assign datard_dataca_address_csr = load_flag ? 2'b00 : (jump_flag ? 2'b10 : (ma_csr ? 2'b11 : 2'b01));
    assign load_lenth = inst_ma[14:12];
    assign csr_commit = ma_ok && ma_csr && !csr_trap_enter;

    

    wire ecall_ma , mret_ma;
    assign ecall_ma = ma_ok && (inst_ma == ECALL);
    assign mret_ma = ma_ok && (inst_ma == MRET);
    assign csr_mret_commit = mret_ma && kernel_mode;



    //interrupt process
    reg [1:0] fault_id;
    reg [1:0] fault_ex;
    reg [1:0] fault_ma;
    //00:normal;01:TLB miss;10:TLB unvalid
    wire [1:0] fetch_fault;
    assign fetch_fault = {invalid_pc,miss_pc};
    //bubble time caused by interrupt
    wire flush_ma = csr_trap_enter || csr_mret_commit;
    //notice bubble time caused by interrupt and jump inst
    wire redirect = flush_ma || jump_ex;

    always @(posedge clk or posedge reset) begin
        if(reset)
            ex_users2_flag <= 1'b0;

        else if(pc_stop || redirect || !id_ok)
            ex_users2_flag <= 1'b0;

        else
            ex_users2_flag <=
                (~inst_id[2]) | inst_id[5];
    end

    always@(posedge clk or posedge reset)begin
        if(reset) begin
            valid_id <= 0;
            valid_ex <= 0;
            valid_ma <= 0;
            valid_wb <= 0;

            fault_id<=2'b00;
            fault_ex<=2'b00;
            fault_ma<=2'b00;
        end
        else begin
        if(!pc_stop) begin
            valid_id <= !redirect;
            fault_id <= redirect ? 0 : fetch_fault;
        end

        valid_ex <= valid_id && !pc_stop && !redirect;
        fault_ex <= (pc_stop || redirect) ? 0 : fault_id;

        valid_ma <= valid_ex && !flush_ma;
        fault_ma <= flush_ma ? 0 : fault_ex;

        valid_wb <= valid_ma && !flush_ma;
        end
    end

    
    assign id_ok = valid_id && !(|fault_id);
    assign ex_ok = valid_ex && !(|fault_ex);
    assign ma_ok = !reset && valid_ma && !(|fault_ma);

    assign csr_oprate = !(ma_ok & ma_csr) ? 2'b00 : ((inst_ma[14:12] == 3'b001) ? 2'b01 : ((inst_ma[19:15] == 5'd0) ? 2'b11 : 2'b10));
    //00: unenable;01: CSRRW;10: CSRRS;11: read

    wire bad_fetch;
    assign bad_fetch = !reset && valid_ma && (|fault_ma);
    //pc vpn to ppn default

    wire bad_data;
    assign bad_data = ma_mem_en && (|stop_hit_ma);
    //ma vpn to ppn default

    wire bad_op;
    assign bad_op = ma_ok && (!supported(inst_ma) || (ma_csr && csr_illegal) || (mret_ma && !kernel_mode));
    //common user use csr default

    wire sync_fault;
    assign sync_fault = bad_fetch || bad_data || bad_op || ecall_ma;
    //this signal used to going in interrupt function
    wire take_irq;
    assign take_irq = !reset && valid_ma && irq_request && !sync_fault && !csr_mret_commit;
    //other hard ware lead interrupt
    //inst interrupt is priority than hard ware 
    assign csr_trap_enter = sync_fault || take_irq;
    //csr_trap_enter include all interrupt

    assign trap_cause =
    bad_fetch ?
        (fault_ma[0] ? IF_MISS : IF_INVALID) :
    bad_op ?
        32'd2 :
    ecall_ma ?
        (kernel_mode ? 32'd11 : 32'd8) :
    bad_data ?
        (stop_hit_ma[2] ? DATA_RO :
        stop_hit_ma[1] ? DATA_MISS :
        DATA_INVALID) :
    take_irq ?
        irq_cause :
        32'd0;
    assign trap_pc_sel = 2'b00;
    assign trap_value_sel = bad_fetch ? 2'b01 : (bad_data ? 2'b10 : (bad_op ? 2'b11 : 2'b00));
    //00:ecall, hard ware interrupt, choose 0; 01:pc TLB miss, choose pc_ma; 10: ma TLB error, choose alu; 11: illegal inst, choose inst_ma

    assign ram_block = bad_op || irq_request;


    //adventure process
    //ex reg can used to stop machine, insert bubble, clean wrong inst
    wire ex_load_flag;
    wire exrd_match_idrs1;
    wire exrd_match_idrs2;

    wire load_bubble_flag;

    wire mard_match_idrs1;
    wire mard_match_idrs2;
    //this signal made pc shutdown one turn
    assign ex_load_flag = (inst_ex[6:2]==5'b00000);
    assign exrd_match_idrs1 = (inst_ex[11:7]==inst_id[19:15])&(inst_ex[11:7]!=5'b00000);
    assign exrd_match_idrs2 = (inst_ex[11:7]==inst_id[24:20])&(inst_ex[11:7]!=5'b00000);
    assign mard_match_idrs1 = (inst_ma[11:7]==inst_id[19:15])&(inst_ma[11:7]!=5'b00000);
    assign mard_match_idrs2 = (inst_ma[11:7]==inst_id[24:20])&(inst_ma[11:7]!=5'b00000);
    assign load_bubble_flag =
        (id_users1_flag &&
            (((ex_load_flag || csr_insn(inst_ex)) &&
            exrd_match_idrs1) ||
            ((load_flag || ma_csr) &&
            mard_match_idrs1))) 
            
            ||

        (id_users2_flag &&
            (((ex_load_flag || csr_insn(inst_ex)) &&
            exrd_match_idrs2) ||
            ((load_flag || ma_csr) &&
            mard_match_idrs2)));


    // 提前一个周期判断前递资格
    // 当前EX -> 下一周期MA
    // 当前MA -> 下一周期WB

    wire ex_userd_flag = writes_rd(inst_ex) &&
                        !ex_load_flag &&
                        !csr_insn(inst_ex);

    wire ma_userd_flag = ma_ok &&
                        writes_rd(inst_ma) &&
                        !load_flag;

    // 提前计算下一周期EX阶段的前递匹配结果
    always @(posedge clk or posedge reset) begin
        if (reset) begin
            mard_match_exrs1 <= 1'b0;
            mard_match_exrs2 <= 1'b0;
            wbrd_match_exrs1 <= 1'b0;
            wbrd_match_exrs2 <= 1'b0;
        end
        else begin
            // 下一周期MA -> EX前递
            mard_match_exrs1 <= id_ok &&
                                ex_ok &&
                                ex_userd_flag &&
                                exrd_match_idrs1;
            mard_match_exrs2 <= id_ok &&
                                ex_ok &&
                                ex_userd_flag &&
                                exrd_match_idrs2;
            // 下一周期WB -> EX前递
            wbrd_match_exrs1 <= id_ok &&
                                ma_userd_flag &&
                                mard_match_idrs1;
            wbrd_match_exrs2 <= id_ok &&
                                ma_userd_flag &&
                                mard_match_idrs2;
        end
    end


    //pc stop only load need, other inst need jump
    assign pc_stop = load_bubble_flag && !redirect;
    //need pc insert bubble, include interrupt, jump
    assign pc_nop_call = redirect || (!pc_stop && (|fetch_fault));

    always@(posedge clk or posedge reset)begin
        if(reset)
            inst_ex<=32'h00000013;
        else if(pc_stop || redirect || !id_ok)  //when load, bubble insert at ex level
            inst_ex<=32'h00000013;//bubble inst (addi x0,x0,0)
        else
            inst_ex<=inst_id;
    end


    always@(posedge clk or posedge reset)begin
        if(reset)begin
        inst_wb<=32'h00000013;
        inst_ma<=32'h00000013;
        end
        else begin
        inst_wb <= (ma_ok && !flush_ma) ? inst_ma : 32'h00000013;
        inst_ma <= (ex_ok && !flush_ma) ? inst_ex : 32'h00000013;
        end
    end


endmodule
