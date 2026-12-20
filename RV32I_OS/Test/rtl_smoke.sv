`timescale 1ns/1ps
// 以独立连线检查实际流水线、CSR、TLB、MMIO、timer。这里用同步数组替代 MEM IP，
// 真实 Controller 收发 8 字节帧。以 UART 字节接口为测试边界。
module os_tb;
    reg clk=0, reset=0;
    wire [31:0] pc_reg, pc_id, pc_ex, pc_ma, inst_id, inst_ex, inst_ma, inst_wb;
    wire [31:0] a_ex,b_ex,rs1_ma,rs2_ma,alu_result_ex,alu_ma,data_wb;
    wire [31:0] mtvec,mepc,irq_cause,trap_cause,csr_write_data,csr_read_data;
    wire [11:0] csr_addr;
    wire [1:0] pc_choose,sel_a,sel_b,sel_ma,csr_oprate,trap_pc_sel,trap_value_sel;
    wire [4:0] imm_sort; wire [9:0] alu_sort;
    wire [3:0] wr_en,write_read;
    wire [2:0] load_lenth;
    wire pc_stop,pc_nop_call,eq,lt,data_wr_en,x0_call,fa,fb,com_sig,use_imm,use_pc;
    wire ma_mem_en,ma_mem_wr,mmio_en,mmio_load_store,mmio_wait;
    wire kernel_mode,irq_request,csr_illegal,csr_trap_enter,csr_mret_commit,csr_commit;
    wire [31:0] va,write_data,mmio_out;
    wire tlb_en,tlb_wr;
    wire [4:0] asid;
    reg [31:0] ram[0:32767], app[0:1023];
    reg [31:0] fetch,ram_q,io_q;
    wire [31:0] rx;
    reg use_io_q;
    wire sys,addr,word_in,done,txdone,wb_ready,frame_error,tx_valid;
    wire input_word,input_done,prog_word,prog_done;
    wire [3:0] command_type;
    wire [7:0] to_pc;
    reg [7:0] from_pc;
    reg rx_valid;
    wire miss_pc,invalid_pc,hit_pc,hit_ma,timer,evicted;
    wire [4:0] ppn_ma,ppn_pc;
    wire [2:0] stop_hit_ma;
    wire [1:0] w_mode,tx_sel;
    wire [31:0] tlb_old,tlb_new;
    wire is_mmio_ma=hit_ma && ppn_ma==5'd31;
    wire tx_en,tx_end,timer_en,timer_clr;
    wire [31:0] tx_data;
    timer clock_slice(.clk(clk),.rst(reset),.en(timer_en),.clr(timer_clr),.timer_up(timer));
    tlb #(.TLB_SIZE(9),.OS_SIZE(5)) test_tlb(.clk(clk),.rst(reset),.en_ma(tlb_en),.vpn_ma(va[31:12]),.asid(asid),
       .w_r(tlb_wr),.ppn_ma(ppn_ma),.hit_ma(hit_ma),.stop_hit_ma(stop_hit_ma),
       .vpn_pc(pc_reg[31:12]),.ppn_pc(ppn_pc),.hit_pc(hit_pc),.miss_pc(miss_pc),.invalid_pc(invalid_pc),
       .tlb_new(tlb_new),.w_mode(w_mode),.tlb_old(tlb_old),.evicted(evicted));
    decoder u_decoder(
      .clk(clk),.reset(reset),.brench_com_equ(eq),.brench_com_sma(lt),
      .inst_id(inst_id),.inst_ex(inst_ex),.inst_ma(inst_ma),.inst_wb(inst_wb),
      .pc_choose(pc_choose),.pc_stop(pc_stop),.pc_nop_call(pc_nop_call),
      .data_wr_en(data_wr_en),.address_a_sel(x0_call),.adv_load_a_sel(fa),.adv_load_b_sel(fb),
      .com_sig(com_sig),.dataa_adv1_adv2_sel(sel_a),.datab_adv1_adv2_sel(sel_b),
      .datab_imm_sel(use_imm),.dataa_address_sel(use_pc),.imm_sort(imm_sort),.alu_sort(alu_sort),
      .wr_en(wr_en),.datard_dataca_address_csr(sel_ma),.load_lenth(load_lenth),
      .ma_mem_en(ma_mem_en),.ma_mem_wr(ma_mem_wr),
      .stop_hit_ma(stop_hit_ma),.miss_pc(miss_pc),.invalid_pc(invalid_pc),
      .is_mmio_ma(is_mmio_ma),.mmio_wait(mmio_wait),.mmio_en(mmio_en),.mmio_load_store(mmio_load_store),
      .kernel_mode(kernel_mode),.irq_request(irq_request),.csr_illegal(csr_illegal),.irq_cause(irq_cause),
      .csr_trap_enter(csr_trap_enter),.csr_mret_commit(csr_mret_commit),
      .csr_commit(csr_commit),.csr_oprate(csr_oprate),.trap_cause(trap_cause),
      .trap_pc_sel(trap_pc_sel),.trap_value_sel(trap_value_sel)
    );
    IF u_if(.clk(clk),.rst(reset),
      .ALU_shortcut(mmio_wait ? pc_ma : alu_result_ex),
      .goto_ker_mtvec(mtvec),.back_program_mepc(mepc),
      .pc_choose(pc_choose),.pc_stop(pc_stop),.NOP_call(pc_nop_call),
      .pc_reg(pc_reg),.mem_read_result(fetch),.pc_ID(pc_id),.inst_ID(inst_id));
    ID u_id(.clk(clk),.rst(reset),.inst_ID(inst_id),.pc_ID(pc_id),
      .inst_WB(inst_wb),.data_WB(data_wb),.shortcut_call(fa||fb),
      .rs1_shortcut_en(fa),.rs2_shortcut_en(fb),.NOP_call(1'b0),
      .writeback_en(data_wr_en),.x0_call(x0_call),
      .pc_EX(pc_ex),.rs1_EX(a_ex),.rs2_EX(b_ex),.inst_EX());
    EX u_ex(.clk(clk),.rst(reset),.Data_A(a_ex),.Data_B_EX(b_ex),
      .Data_MEM(data_wb),.PC_EX(pc_ex),.inst(inst_ex[31:7]),
      .sel_ImmGen_EX(imm_sort),.BrUn_EX(com_sig),.sel_A_EX(sel_a),.sel_B_EX(sel_b),
      .datab_imm_sel(use_imm),.dataa_pc_sel(use_pc),.sel_ALU_EX(alu_sort),.BrEq(eq),.BrLT(lt),
      .ALU_out(alu_ma),.ALU_out_logic(alu_result_ex),.Data_A_MA(rs1_ma),.Data_B_MA(rs2_ma),.PC_MA(pc_ma));
    MA u_ma(.clk(clk),.rst(reset),.pc_MA(pc_ma),.ALU_MA(alu_ma),
      .rs1_MA(rs1_ma),.rs2_MA(rs2_ma),.inst_MA(inst_ma),.data_sel(sel_ma),
      .write_in_mode(wr_en),.load_funct3(load_lenth),.mem_en(ma_mem_en),.mem_wr(ma_mem_wr),
      .tlb_en(tlb_en),.tlb_wr(tlb_wr),.vpn_ma(va),.write_read(write_read),.write_data(write_data),
      .read_result(use_io_q ? io_q : ram_q),.csr_addr(csr_addr),
      .csr_write_data(csr_write_data),.csr_read_data(csr_read_data),.data_WB(data_wb));

    wire [31:0] trap_value=(trap_value_sel==1) ? pc_ma :
       (trap_value_sel==2) ? alu_ma : (trap_value_sel==3) ? inst_ma : 32'd0;
    csr u_csr(.clk(clk),.rst(reset),.time_exhaust(timer),.tlb_replace(evicted),
      .input_frame_arrive(input_word),.input_all_arrive(input_done),.system_control_arrive(sys),
      .command_type(command_type),.program_frame_arrive(prog_word),.program_all_arrive(prog_done),
      .ssd_address_arrive(addr),.ssd_frame_arrive(word_in),.ssd_all_arrive(done),
      .output_frame_send(txdone),.frame_error(frame_error),
      .csr_addr(csr_addr),.csr_data_in(csr_write_data),.csr_oprate(csr_oprate),
      .csr_commit(csr_commit),.csr_data_out(csr_read_data),.csr_illegal(csr_illegal),
      .irq_request(irq_request),.irq_cause(irq_cause),.trap_enter(csr_trap_enter),
      .trap_pc(pc_ma),.trap_cause(trap_cause),.trap_value(trap_value),.mret_commit(csr_mret_commit),
      .mtvec_out(mtvec),.mepc_out(mepc),.tlb_asid(asid),.kernel_mode(kernel_mode));


    mmio u_mmio(.clk(clk),.rst(reset),.en(mmio_en),.load_store(mmio_load_store),
      .addr({2'b00,alu_ma[11:2]}),.data_store(write_data),.data_load(mmio_out),
      .mmio_wait(mmio_wait),.tlb_old(tlb_old),.tlb_new(tlb_new),.w_mode(w_mode),
      .timer_en(timer_en),.timer_clr(timer_clr),.wb_en(tx_en),.wb_finish(tx_end),.wb_display(),
      .wb_sel(tx_sel),.wb_data(tx_data),.wb_ready(wb_ready),.wb_done(txdone),.uart_rx_data(rx));
    wire [3:0] be=write_read << va[1:0];
    wire [31:0] din=write_data << {va[1:0],3'b000};
    Controller uart_ctl(.clk(clk),.rst(reset),.data_in(from_pc),.data_valid(rx_valid),
      .location(),.command_type(command_type),.data_out(rx),
      .irq_sys(sys),.irq_input_word(input_word),.irq_input_done(input_done),
      .irq_program_word(prog_word),.irq_program_done(prog_done),
      .irq_mem_addr(addr),.irq_mem_word(word_in),.irq_mem_done(done),.frame_error(frame_error),
      .writeback_en(tx_en),.writeback_finish(tx_end),.writeback_sel(tx_sel),.writeback_data(tx_data),
      .writeback_ready(wb_ready),.writeback_done(txdone),.tx_data(to_pc),.tx_valid(tx_valid),.tx_ready(1'b1));
    function [7:0] sum8(input [7:0] c,input [31:0] d);
        sum8=c+d[7:0]+d[15:8]+d[23:16]+d[31:24];
    endfunction
    task packet(input [7:0] c,input [31:0] d);
        integer j;
        reg [63:0] bytes;
        begin
            bytes={sum8(c,d),d,c,16'haaaa};
            for(j=0;j<8;j=j+1)begin
                from_pc=bytes[j*8+:8];rx_valid=1;
                @(negedge clk);rx_valid=0;@(negedge clk);
            end
        end
    endtask
    integer lane,t,pos;
    reg [2:0] tx_i=0;
    reg [55:0] packet_out;
    wire [7:0] code=packet_out[23:16];
    wire [31:0] payload=packet_out[55:24];
    reg got_end=0;
    reg [31:0] requested,signal_word;
    reg [159:0] textbuf;
    always #5 clk=~clk;
    always @(posedge clk) if (!reset) begin
        if(!pc_stop && hit_pc) fetch<=ram[{ppn_pc,pc_reg[11:2]}];
        if(hit_ma && !is_mmio_ma && !csr_trap_enter) begin
            ram_q<=ram[{ppn_ma,va[11:2]}];
            for(lane=0;lane<4;lane=lane+1) if(be[lane])
              ram[{ppn_ma,va[11:2]}][lane*8+:8]<=din[lane*8+:8];
        end
        use_io_q<=mmio_en && mmio_load_store;
        io_q<=mmio_out;
        if(mmio_wait) $fatal(1,"MMIO skipped");
        if(csr_trap_enter) $display("trap %h pc %h val %h",trap_cause,pc_ma,trap_value);
        if(frame_error) $fatal(1,"controller rejected input");
        if(tx_valid) begin
            tx_i<=tx_i+1'b1;
            if(tx_i!=7) packet_out[tx_i*8+:8]<=to_pc;
            else begin
                if(packet_out[15:0]!==16'haaaa || to_pc!==sum8(code,payload)) $fatal(1,"bad TX frame");
                $display("CMD=%h data=%h cycle=%d",code,payload,t);
                case(code)
                    8'h4a: requested<=payload;
                    8'h40: got_end<=~got_end;
                    8'h38: begin textbuf[pos*32+:32]<=payload;pos<=pos+1; end
                    8'h30: if(payload!==0) $fatal(1,"bad IO finish");
                    8'h3a: begin
                        signal_word<=payload;
                        if(payload[7:0]==9)$fatal(1,"kernel stopped");
                    end
                    default: $fatal(1,"unexpected CMD");
                endcase
            end
        end
        t<=t+1;
        if(t>1400000) $fatal(1,"timeout pc %h cause %h",pc_ma,u_csr.mcause);
    end
    // 每帧留 450 拍。地址和完成帧与数据帧分开发。
    task supply(input [31:0] location);
        integer i;
        begin
            @(got_end); if(requested!==location)$fatal(1,"read address");
            repeat(240) @(negedge clk);
            packet(8'h4a,location);
            for(i=0;i<1024;i=i+1)begin
                repeat(450) @(negedge clk);
                packet(8'h48,(location==32'h4000) ? (i==512 ? 32'h00050001 : 0) : app[i]);
            end
            repeat(450) @(negedge clk);
            packet(8'h40,0);
        end
    endtask
    initial begin
        $readmemh("os.hex",ram); $readmemh("hello.hex",app);
        reset=1;t=0;rx_valid=0;pos=0;signal_word=0;
        repeat(4) @(negedge clk);
        // 测试台代入约定的第 5 条固定映射。原 tlb.v 只复位前四条。
        test_tlb.tlb[4]=32'h800007fe;reset=0;
        supply(32'h4000);
        wait(signal_word==2);
        repeat(210) @(negedge clk); packet(8'h21,1);
        supply(32'h5000);
        wait(signal_word[7:0]==8);
        if(signal_word[31:24]!=0 || pos!=5 || textbuf!==160'h00000a214932335652206d6f7266206f6c6c6548)
            $fatal(1,"unexpected output %h",textbuf);
        $display("RTL PASS hello and exit, cycles %d",t);$finish;
    end
endmodule
