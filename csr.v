module csr(
    input clk,
    input rst,

    // 输入的所有中断信号(TLB,ecall事件由外界处理,并在trap_cause进入这里)
    input time_exhaust,                         //时间片耗尽中断

    input tlb_replace,                          //有TLB映射被替换下来

    input input_frame_arrive,                   //input数据到达一帧
    input input_all_arrive,                     //input输入数据全部到达

    input system_control_arrive,                //系统控制指令到达
    input [3:0] command_type,                   // Controller 的系统指令类型

    input program_frame_arrive,                 //输入新程序数据的一帧到达
    input program_all_arrive,                   //输入的新程序的数据全部到达

    input ssd_address_arrive,                   //内存端发送地址到达
    input ssd_frame_arrive,                     //内存端发送数据一帧到达
    input ssd_all_arrive,                       //内存端发送数据全部到达

    input output_frame_send,                    //并不需要全部发送完成中断
    input frame_error,                          // 串口接收错误

    //与流水线交互的端口
    input [11:0] csr_addr,                      //csr寄存器地址
    input [31:0] csr_data_in,                   //来自rs1的数据
    input [1:0] csr_oprate,                     //csr操作类型
    input csr_commit,                           //本次csr指令确认执行

    output [31:0] csr_data_out,                 //csr输出
    output csr_illegal,                         //非法访问CSR

    //中断及异常控制(所以总的来看,中断被分为了两种类型,一种是cpu可以"预见"的中断,这种就是TLB和ecall,这种中断由decoder管理
    //另一种是由其他硬件引起的中断,不可"预见",这种则是由csr管理)
    output irq_request,                         //请求CPU响应硬件中断
    output [31:0] irq_cause,                    //当前选中的硬件中断原因(只单独区分时间片耗尽)

    input trap_enter,                           //确认进入内核(主要应对进入内核的指令,TLB,Ecall)
    input [31:0] trap_pc,                       //需要保存的返回地址
    input [31:0] trap_cause,                    //本次进入内核的原因(主要存储TLB,Ecall事件)
    input [31:0] trap_value,                    //当发生中断时,需要保存的某些值

    input mret_commit,                          //确认执行MRET

    //输出到CPU其他模块
    output [31:0] mtvec_out,                    //中断入口地址
    output [31:0] mepc_out,                     //中断返回地址
    output [4:0] tlb_asid,                      //实际送往TLB的进程编号
    output kernel_mode                          //1内核态，0用户态
);


    reg [31:0] mtvec;                           //中断处理函数入口
    reg [31:0] mepc;                            //进入内核态时保存的pc值,可以用于返回程序
    reg [31:0] mstatus;                         //标记进入内核前的运行状态
    reg [31:0] mscratch;                        //保存一些内核运行时的中间数据,比如栈指针
    //上面是一些标准符合规范的寄存器

    reg [11:0] event_status;                    //TLB事件,ecall事件都不会记录标志,会直接处理
    reg [11:0] event_enable;                    //对中断信号能否响应的控制
    reg [4:0] asid;                             //当前运行进程的编号
    reg [3:0] sys_cmd;                          //来自系统的控制指令类型
    //上面是自定义寄存器

    // mstatus 保存中断使能和原运行模式，mcause 保存进入内核的原因。
    reg [31:0] mcause;
    reg [31:0] mtval;
    reg current_mode;                           // 1 内核态，0 用户态

    localparam [11:0] CSR_MSTATUS      = 12'h300,
                      CSR_MTVEC        = 12'h305,
                      CSR_MSCRATCH     = 12'h340,
                      CSR_MEPC         = 12'h341,
                      CSR_MCAUSE       = 12'h342,
                      CSR_MTVAL        = 12'h343,
                      CSR_EVENT_STATUS = 12'h7C0,
                      CSR_EVENT_ENABLE = 12'h7C2,
                      CSR_ASID         = 12'h7C3,
                      CSR_SYS_CMD      = 12'h7C4;

    // CSRRS 的 rs1 编号为 x0 时，decoder 选择 OP_READ。
    localparam [1:0] OP_IDLE  = 2'b00,
                     OP_WRITE = 2'b01,          // CSRRW
                     OP_SET   = 2'b10,          // CSRRS
                     OP_READ  = 2'b11;

    localparam [31:0] IRQ_TIMER    = 32'h8000_0007,
                      IRQ_EXTERNAL = 32'h8000_000B;

    assign mtvec_out = mtvec;
    assign mepc_out = mepc;
    assign kernel_mode = current_mode;
    assign tlb_asid = current_mode ? 5'd0 : asid;

    // 组合读出旧值，MA 在写 CSR 的同一上升沿将旧值送入写回通路。
    //根据送入的地址输出对应寄存器的值
    reg [31:0] read_data;
    reg addr_valid;
    always @(*) begin
        addr_valid = 1'b1;
        case (csr_addr)
            CSR_MSTATUS:      read_data = mstatus;
            CSR_MTVEC:        read_data = mtvec;
            CSR_MSCRATCH:     read_data = mscratch;
            CSR_MEPC:         read_data = mepc;
            CSR_MCAUSE:       read_data = mcause;
            CSR_MTVAL:        read_data = mtval;
            CSR_EVENT_STATUS: read_data = {20'd0, event_status};
            CSR_EVENT_ENABLE: read_data = {20'd0, event_enable};
            CSR_ASID:         read_data = {27'd0, asid};
            CSR_SYS_CMD:      read_data = {28'd0, sys_cmd};
            default: begin
                read_data = 32'd0;
                addr_valid = 1'b0;
            end
        endcase
    end

    //访问csr之后产生的输出
    wire write_op = (csr_oprate == OP_WRITE) || (csr_oprate == OP_SET);     //写操作标志位,也就是执行操作CSRRW,CSRRS
    wire csr_access = (csr_oprate != OP_IDLE) && !rst;                      //标记目前正在访问csr
    assign csr_illegal = csr_access && (!current_mode || !addr_valid ||
        (write_op && csr_addr == CSR_SYS_CMD));                             //访问时权限不足,访问的csr不存在,向不允许CPU(或者说操作系统)写入的csr写入都会引起非法访问警告
    assign csr_data_out = (csr_access && !csr_illegal) ? read_data : 32'd0; //要保证非法访问不能得到正确结果
    wire csr_write = csr_commit && write_op && !csr_illegal && !trap_enter && !mret_commit;     //这里略有点冗余,正常只要和commit与即可确认是不是真的要写csr
    wire [31:0] write_data = (csr_oprate == OP_SET) ? (read_data | csr_data_in) : csr_data_in;  //对擦除写入和精确写入做一个mux

    // Timer 自己保持到期信号，由 MMIO 清零。其余 11 路是需要锁存的脉冲。
    // TLB 只有换出事件在此记录，查询异常由流水线选定后送入 trap_cause。
    wire [11:1] new_events = {
        frame_error,                            // 11
        tlb_replace,                            // 10
        ssd_all_arrive,                         // 9
        ssd_frame_arrive,                       // 8
        ssd_address_arrive,                     // 7
        output_frame_send,                      // 6
        program_all_arrive,                     // 5
        program_frame_arrive,                   // 4
        system_control_arrive,                  // 3
        input_all_arrive,                       // 2
        input_frame_arrive                      // 1
    };                                          
    reg [11:1] event_pending;
    always @(*) begin
        event_status = {event_pending, time_exhaust};
    end
    //event_status记录并持久化传进来的中断,并根据操作系统需要,清除一些中断标志位

    // EVENT_STATUS 写 1 清除。只取 rs1 掩码，避免回写旧值时误清其他位。
    wire [11:1] clear_events = (csr_write && csr_addr == CSR_EVENT_STATUS)
                               ? csr_data_in[11:1] : 11'd0;
    always @(posedge clk or posedge rst) begin
        if (rst) begin
            event_pending <= 11'd0;
            sys_cmd <= 4'd0;
        end
        else begin
            //and做中断清除,or做中断持久化
            event_pending <= (event_pending & ~clear_events) | new_events;
            if (system_control_arrive) //只有系统控制命令到来时,syscmd才更新内容
                sys_cmd <= command_type;
        end
    end

    // 用户态可响应已使能的机器中断。内核态还需 MIE=1，避免重复进入。
    wire [11:0] enabled_events = event_status & event_enable;
    assign irq_request = !rst && (!current_mode || mstatus[3]) && (|enabled_events);
    //唤起操作系统,首先需要有被激活中断,然后进入操作系统的时候不能被唤起并跳转
    assign irq_cause = !irq_request ? 32'd0 :
                       enabled_events[0] ? IRQ_TIMER : IRQ_EXTERNAL;
    //对于进入操作系统的原因,只单独区分时间片耗尽这一种

    // trap_enter 由流水线确认。中断请求本身不会修改 mepc 或运行模式。
    always @(posedge clk or posedge rst) begin
        if (rst) begin
            mtvec <= 32'd0;
            mepc <= 32'd0;
            mstatus <= 32'd0;
            mscratch <= 32'd0;
            mcause <= 32'd0;
            mtval <= 32'd0;
            event_enable <= 12'd0;
            asid <= 5'd0;
            current_mode <= 1'b1;
        end
        else if (trap_enter) begin
            mepc <= {trap_pc[31:2], 2'b00};
            mcause <= trap_cause;
            mtval <= trap_value;
            mstatus[12:11] <= current_mode ? 2'b11 : 2'b00;  // MPP
            mstatus[7] <= mstatus[3];                       // MPIE 保存 MIE
            mstatus[3] <= 1'b0;
            current_mode <= 1'b1;
        end
        else if (mret_commit && current_mode) begin
            current_mode <= (mstatus[12:11] == 2'b11);
            mstatus[3] <= mstatus[7];
            mstatus[7] <= 1'b1;
            mstatus[12:11] <= 2'b00;
        end
        else if (csr_write) begin
            case (csr_addr)
                CSR_MSTATUS: begin
                    // 仅支持 M、U 两种模式，其余状态位保持为 0。
                    mstatus[12:11] <= (write_data[12:11] == 2'b11) ? 2'b11 : 2'b00;
                    mstatus[7] <= write_data[7];
                    mstatus[3] <= write_data[3];
                end
                CSR_MTVEC:        mtvec <= {write_data[31:2], 2'b00};
                CSR_MEPC:         mepc <= {write_data[31:2], 2'b00};
                CSR_MSCRATCH:     mscratch <= write_data;
                CSR_MCAUSE:       mcause <= write_data;
                CSR_MTVAL:        mtval <= write_data;
                CSR_EVENT_ENABLE: event_enable <= write_data[11:0];
                CSR_ASID:         asid <= write_data[4:0];
                default: begin end
            endcase
        end
    end
endmodule