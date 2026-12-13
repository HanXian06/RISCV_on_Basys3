//=============================================================================
// 状态/方向由地址决定，word 只当内容
// 输出时序不同
//    timer_en   保持型
//    timer_clr  单拍脉冲
//    w_mode     单拍脉冲
//    wb_en      保持型，一直举到 Controller 回 ready
//    data_load  纯组合
//
//  地址表
//   ────────┬──────────────────────────────────────────────
//    0x000  │ 定时器  运行（en=1, 不清零）                  
//    0x001  │ 定时器  暂停（en=0, 不清零，保留计数值）       
//    0x002  │ 定时器  清零（en=0 + clr 一拍，清完停在 0）    
//   ────────┼──────────────────────────────────────────────
//    0x100  │ 串口 IO   地址帧                    
//    0x101  │ 串口 IO   数据帧     
//    0x102  │ 串口 IO   完成帧                       
//    0x103  │ 串口 Mem  地址帧         
//    0x104  │ 串口 Mem  数据帧           
//    0x105  │ 串口 Mem  完成帧                       
//    0x106  │ 串口      请求用户输入（Controller 无入口）    
//   ────────┼──────────────────────────────────────────────
//    0x200  │ TLB  load    读回被挤出的旧条目
//    0x201  │ TLB  valid   0 -> 1
//    0x202  │ TLB  valid   1 -> 0
//    0x203  │ TLB  权限    0 -> 1（read_only=1，只读）
//    0x204  │ TLB  权限    1 -> 0（read_only=0，可写）
//    0x205  │ TLB  写一条新映射，挤掉最老的
//   ────────┴──────────────────────────────────────────────
//=============================================================================

module mmio (
    input             clk,
    input             rst,

    //---------------- 来自 CPU 的 MA 阶段 ----------------
    input             en,
    input             load_store,  // 1 = load，0 = store
    input      [11:0] addr,
    input      [31:0] data_store,
    output     [31:0] data_load,
    output            mmio_wait,

    //---------------- TLB ----------------
    input      [31:0] tlb_old,
    output reg [31:0] tlb_new,
    output reg  [1:0] w_mode,

    //---------------- 定时器 ----------------
    output reg        timer_en,
    output reg        timer_clr,

    //---------------- 串口发送（接 Controller） ----------------
    output reg        wb_en,
    output reg        wb_finish,
    output reg        wb_display,//没有接收端口吧
    output reg  [1:0] wb_sel,
    output reg [31:0] wb_data,
    input             wb_ready,
    input             wb_done,

    //---------------- 串口接收 ----------------
    input      [31:0] uart_rx_data
);
    //  地址常量
    localparam [3:0] DEV_TIMER = 4'h0;
    localparam [3:0] DEV_UART  = 4'h1;
    localparam [3:0] DEV_TLB   = 4'h2;

    localparam [3:0] T_RUN  = 4'd0;   // 运行
    localparam [3:0] T_STOP = 4'd1;   // 暂停，保留计数值
    localparam [3:0] T_CLR  = 4'd2;   // 清零

    localparam [3:0] U_IO_ADDR = 4'd0;    // IO   地址帧
    localparam [3:0] U_IO_DATA = 4'd1;    // IO   数据帧
    localparam [3:0] U_IO_DONE = 4'd2;    // IO   完成帧
    localparam [3:0] U_MA_ADDR = 4'd3;    // Mem  地址帧
    localparam [3:0] U_MA_DATA = 4'd4;    // Mem  数据帧
    localparam [3:0] U_MA_DONE = 4'd5;    // Mem  完成帧
    localparam [3:0] U_REQ_IN  = 4'd6;    // 请求用户输入

    localparam [3:0] L_NOP     = 4'd0;
    localparam [3:0] L_VALID_1 = 4'd1;    // valid 0 -> 1
    localparam [3:0] L_VALID_0 = 4'd2;    // valid 1 -> 0
    localparam [3:0] L_RO_1    = 4'd3;    // read_only 0 -> 1
    localparam [3:0] L_RO_0    = 4'd4;    // read_only 1 -> 0
    localparam [3:0] L_FILL    = 4'd5;    // 写新映射

    localparam [1:0] W_NONE  = 2'b00;
    localparam [1:0] W_VALID = 2'b01;
    localparam [1:0] W_RO    = 2'b10;
    localparam [1:0] W_FILL  = 2'b11;

    //  load 通路：纯组合
    assign data_load = (load_store && (addr[11:8] == DEV_TLB))  ? tlb_old      :
                       (load_store && (addr[11:8] == DEV_UART)) ? uart_rx_data :
                                                                  32'd0;

    //  反压：发一帧要 8 个时钟
    wire uart_store_req = en && !load_store
                       && (addr[11:8] == DEV_UART)
                       && (addr[3:0]  != U_REQ_IN);
    assign mmio_wait = uart_store_req && wb_en;
    
    //  一次性执行标志
    reg req_taken;
    wire fire = en && !req_taken && !mmio_wait;
    always @(posedge clk or posedge rst) begin
        if (rst) begin
            tlb_new    <= 32'd0;
            w_mode     <= W_NONE;
            timer_en   <= 1'b0;
            timer_clr  <= 1'b0;
            wb_en      <= 1'b0;
            wb_finish  <= 1'b0;
            wb_display <= 1'b0;
            wb_sel     <= 2'b00;
            wb_data    <= 32'd0;
            req_taken  <= 1'b0;
        end
        else begin
            //脉冲型每拍默认归零；保持型不动
            timer_clr  <= 1'b0;
            w_mode     <= W_NONE;
            wb_display <= 1'b0;
            //这一帧被 Controller 收下了
            if (wb_en && wb_ready) begin
                wb_en <= 1'b0;
            end
            //一次性执行标志
            if (!en) begin
                req_taken <= 1'b0;
            end
            else if (fire) begin
                req_taken <= 1'b1;
            end
            //译码
            if (fire) begin
                case (addr[11:8])
                    DEV_TIMER: begin
                        case (addr[3:0])
                            T_RUN: begin
                                timer_en  <= 1'b1;
                            end
                            T_STOP: begin
                                timer_en  <= 1'b0;
                            end
                            T_CLR: begin
                                timer_en  <= 1'b0;   
                                timer_clr <= 1'b1;   
                            end
                            default: begin
                            end
                        endcase
                    end
                    DEV_UART: begin
                        if (!load_store) begin
                            case (addr[3:0])
                                U_IO_ADDR: begin
                                    wb_en     <= 1'b1;
                                    wb_finish <= 1'b0;
                                    wb_sel    <= 2'b00;   // 屏幕 + 地址
                                    wb_data   <= data_store;
                                end
                                U_IO_DATA: begin
                                    wb_en     <= 1'b1;
                                    wb_finish <= 1'b0;
                                    wb_sel    <= 2'b01;   // 屏幕 + 数据
                                    wb_data   <= data_store;
                                end
                                U_IO_DONE: begin
                                    wb_en     <= 1'b1;
                                    wb_finish <= 1'b1;    // 完成帧，sel 低位不用
                                    wb_sel    <= 2'b00;
                                end
                                U_MA_ADDR: begin
                                    wb_en     <= 1'b1;
                                    wb_finish <= 1'b0;
                                    wb_sel    <= 2'b10;   // 内存 + 地址
                                    wb_data   <= data_store;
                                end
                                U_MA_DATA: begin
                                    wb_en     <= 1'b1;
                                    wb_finish <= 1'b0;
                                    wb_sel    <= 2'b11;   // 内存 + 数据
                                    wb_data   <= data_store;
                                end
                                U_MA_DONE: begin
                                    wb_en     <= 1'b1;
                                    wb_finish <= 1'b1;
                                    wb_sel    <= 2'b10;
                                end
                                U_REQ_IN: begin
                                    wb_display <= 1'b1;
                                end
                                default: begin
                                end
                            endcase
                        end
                    end
                    DEV_TLB: begin
                        if (!load_store) begin
                            case (addr[3:0])
                                L_NOP: begin
                                    w_mode <= W_NONE;
                                end
                                L_VALID_1: begin
                                    //方向由地址定，这一位写死成 1
                                    tlb_new <= {1'b1, data_store[30:0]};
                                    w_mode  <= W_VALID;
                                end
                                L_VALID_0: begin
                                    //这一位写死成 0
                                    tlb_new <= {1'b0, data_store[30:0]};
                                    w_mode  <= W_VALID;
                                end
                                L_RO_1: begin
                                    //read_only 置 1，这条变只读
                                    tlb_new <= {data_store[31:1], 1'b1};
                                    w_mode  <= W_RO;
                                end
                                L_RO_0: begin
                                    //read_only 清 0，这条变可写
                                    tlb_new <= {data_store[31:1], 1'b0};
                                    w_mode  <= W_RO;
                                end
                                L_FILL: begin
                                    //整条原样写进去
                                    tlb_new <= data_store;
                                    w_mode  <= W_FILL;
                                end
                                default: begin
                                end
                            endcase
                        end
                    end
                    default: begin
                    end
                endcase
            end
        end
    end

endmodule