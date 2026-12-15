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
    output [1:0] trap_value_sel,
    );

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
    assign data_wr_en = inst_wb[4]|inst_wb[2]|(~inst_wb[5]);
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
    wire wb_load_flag;
    assign wb_load_flag = (inst_wb[6:2] == 5'b00000);
    wire load_flag;
    assign load_flag = (inst_ma[6:2]==5'b00000); 
    wire ma_csr;
    assign ma_csr =(inst_ma[6:0] == 7'b1110011) && ((inst_ma[14:12] == 3'b001) || (inst_ma[14:12] == 3'b010));

    assign com_sig = inst_ex[13];

    wire ma_userd_flag;
    assign ma_userd_flag = writes_rd(inst_ma);
    assign wb_userd_flag = writes_rd(inst_wb);
    //use rd reg include 01100,00100,00000,11001,01101,00101,11011

    wire mard_match_exrs1;
    wire wbrd_match_exrs1;
    wire ex_users1_flag;
    assign mard_match_exrs1 = (inst_ma[11:7]==inst_ex[19:15])&(inst_ex[19:15]!=5'b00000);
    assign wbrd_match_exrs1 = (inst_wb[11:7]==inst_ex[19:15])&(inst_ex[19:15]!=5'b00000);
    assign ex_users1_flag = (~inst_ex[2])|((~inst_ex[3])&inst_ex[6]);

    wire pc_need_flag;
    wire adv1_dataa_flag;
    wire adv2_dataa_flag;


    wire mard_match_exrs2;
    wire wbrd_match_exrs2;
    wire ex_users2_flag;
    assign mard_match_exrs2 = (inst_ma[11:7]==inst_ex[24:20])&(inst_ex[24:20]!=5'b00000);
    assign wbrd_match_exrs2 = (inst_wb[11:7]==inst_ex[24:20])&(inst_ex[24:20]!=5'b00000);
    assign ex_users2_flag = (~inst_ex[2])|(inst_ex[5]);

    wire imm_need_flag;
    wire adv1_datab_flag;
    wire adv2_datab_flag;

    assign pc_need_flag = (inst_ex[6:2]==5'b11011)|((inst_ex[6:2]==5'b00101))|(inst_ex[6:2]==5'b11000);
    //11011,00101,11000 (jal, auipc, brench)
    assign adv1_dataa_flag = ma_userd_flag&mard_match_exrs1&ex_users1_flag&~load_flag&~ma_csr;
    assign adv2_dataa_flag = wb_userd_flag&wbrd_match_exrs1&ex_users1_flag&~wb_load_flag;
    

    assign imm_need_flag = ((inst_ex[6])|(~inst_ex[5])|(~inst_ex[4])|(inst_ex[3])|(inst_ex[2]));
    //only r type don't need imm
    assign adv1_datab_flag = ma_userd_flag&mard_match_exrs2&ex_users2_flag&~load_flag&~ma_csr;
    assign adv2_datab_flag = wb_userd_flag&wbrd_match_exrs2&ex_users2_flag&~wb_load_flag;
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

    assign ma_mem_en = (load_flag || storage_flag) && !is_mmio_ma;
    assign ma_mem_wr = ma_mem_en && storage_flag;
    assign mmio_en = (load_flag || storage_flag) && is_mmio_ma && kernel_mode;
    assign mmio_load_store = mmio_en && load_flag;

    assign wr_en = storage_flag?(inst_ma[13]?4'b1111:(inst_ma[12]?4'b0011:4'b0001)):4'b0000;

    assign datard_dataca_address_csr = load_flag ? 2'b00 : (jump_flag ? 2'b10 : (ma_csr ? 2'b11 : 2'b01));

    assign load_lenth = inst_ma[14:12];

    assign csr_oprate = !ma_csr ? 2'b00 : ((inst_ma[14:12] == 3'b001) ? 2'b01 : ((inst_ma[19:15] == 5'd0) ? 2'b11 : 2'b10));
    //00: unenable;01: CSRRW;10: CSRRS;11: read




    //adventure process
    //ex reg can used to stop machine, insert bubble, clean wrong inst
    reg load_bubble_flag_delay;
    reg adv_address_sel_delay;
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
    assign load_bubble_flag = (ex_load_flag&((id_users1_flag&exrd_match_idrs1)|(id_users2_flag&exrd_match_idrs2)))|
                              (load_flag   &((id_users1_flag&mard_match_idrs1)|(id_users2_flag&mard_match_idrs2)));

    assign pc_stop = load_bubble_flag;

    always@(posedge clk or posedge reset)begin
        if(reset)
            inst_ex<=32'h00000013;
        else if (load_bubble_flag | adv_address_sel | adv_address_sel_delay)
            inst_ex<=32'h00000013;//bubble inst (addi x0,x0,0)
        else
            inst_ex<=inst_id;
    end

    always@(posedge clk) begin
        adv_address_sel_delay<=adv_address_sel;
    end

    always@(posedge clk or posedge reset)begin
        if(reset)begin
        inst_wb<=32'h00000013;
        inst_ma<=32'h00000013;
        end
        else begin
        inst_wb<=inst_ma;
        inst_ma<=inst_ex;
        end
    end


endmodule
