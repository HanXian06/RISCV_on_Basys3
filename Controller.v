`timescale 1ns / 1ps

/*===================== 模块作用与连接 =====================*/
// 电脑软件先判断输入属于 Sys、IO、Memory 还是默认程序流，再按格式打包。
// 接收时，这些名称说明数据来自电脑端的哪一类输入。本模块检查 UART_RX 解出的字节，
// 把一整帧中的位置、类型和数据交给 CPU，同时将对应的中断拉高一个时钟周期。
// CPU 写回时，本模块将一个 word 和两位选择信号打包，通过字节接口交给已有的 UART_TX。
// 电脑端的标识符识别和回车处理仍由电脑软件完成；收包和发包使用各自的状态机，可以同时工作。

// UART_RX 和 UART_TX 均由顶层单独连接。
// UART_RX.rx_data 接 data_in，UART_RX.rx_valid 接 data_valid，双方使用同一个 clk。
// 发送方向连接 tx_data -> UART_TX.tx_data、tx_valid -> UART_TX.tx_valid，
// UART_TX.tx_ready 反向接回 tx_ready；只有 valid 和 ready 同时为 1 的上升沿才交付一个字节。

/*===================== 收发帧格式 =====================*/
// 一帧固定 8Byte：AA AA | CMD | D0 D1 D2 D3 | SUM8
// CMD 的高 4bit 表示位置，低 4bit 表示指令类型，即 {位置[3:0], 类型[3:0]}。
// 接收时位置表示电脑端来源，发送时位置表示电脑端接收目标。
// 位置：0=默认程序流，2=Sys，3=IO INPUT，4=Memory。
// 类型：0=传输完成，1=启动进程，2=选择新程序，4=关机，8=数据，A=地址。
// 接收方向：Sys 只接受类型 1/2/4，IO 和默认程序流只接受 8/0，Memory 只接受 A/8/0。
// CPU 写回可发送 IO/Memory 的地址帧、数据帧和完成帧，由 writeback_sel 和 writeback_finish 选择。

// 四个数据字节按低字节到高字节发送：D0 放到 data_out[7:0]，D3 放到 [31:24]。
// 例如依次收到 78 56 34 12，最后交出的 word 就是 32'h1234_5678。
// SUM8 = (CMD + D0 + D1 + D2 + D3) 的低 8bit，两个 AA 和校验字节本身都不参与累加。

// 只有指令类型为 0 才表示传输完成，此时四个数据字节必须全为 0。
// 数据帧中的 32'h0000_0000、地址帧中的地址 0 都是正常内容，不表示传输结束。
// data_out 原样交付这四个字节；地址范围、是否对齐、连续数据对应哪个地址，交给后续逻辑处理。

// 接收时，一帧通过校验后才更新输出；校验不通过时保留上一次的结果，只拉高 frame_error。
// 收到半帧后若没有新字节，本模块会一直等待，没有超时退出；需要丢弃残帧时拉高 rst。
module Controller (
    input             clk,                // 与 UART_RX、后续接收逻辑共用的时钟
    input             rst,                // 高有效异步复位，清空正在接收的帧、输出和中断

    // UART输入
    input      [7:0]  data_in,            // rx_data，一次送入一个完整字节
    input             data_valid,         // rx_valid，拉高时表示本拍的 data_in 有效

    // 解包结果：各类帧共用下面三项输出，根据中断判断这一帧应交给谁
    output reg [3:0]  location,           // CMD[7:4]，说明电脑端把这一帧标成了哪种来源
    output reg [3:0]  command_type,       // CMD[3:0]，系统指令还需靠它区分启动、选择程序和关机
    output reg [31:0] data_out,           // 四个数据字节组成的 word，也可作为地址或系统指令参数

    // 八路事件中断：均拉高一个 clk 周期，不会一直保持到 CPU 读取或应答
    output reg        irq_sys,            // INPUT 种类1：收到系统控制指令，读取 command_type 和 data_out
    output reg        irq_input_word,     // INPUT 种类2：收到一个输入 word，读取 data_out
    output reg        irq_input_done,     // INPUT 种类2：收到完成帧，表示这一轮输入结束
    output reg        irq_program_word,   // INPUT 种类3：收到一个程序 word，读取 data_out
    output reg        irq_program_done,   // INPUT 种类3：收到完成帧，表示这一轮程序传输结束
    output reg        irq_mem_addr,       // Memory：收到地址帧，data_out 就是对方发来的完整地址
    output reg        irq_mem_word,       // Memory：收到一个数据 word，读取 data_out
    output reg        irq_mem_done,       // Memory：收到完成帧，表示这一轮内存传输结束
    output reg        frame_error,        // 校验错、位置/类型不支持或完成帧数据非零时，拉高一拍

    // CPU 写回接口：只在 writeback_en 和 writeback_ready 同时为 1 的上升沿接收一次请求。
    // CPU 应保持使能、完成标志、选择信号和数据，直到请求被接收；之后即可撤销使能或准备下一份数据。
    // 若忙时只给一个时钟的使能脉冲，本模块不会保存它，CPU 需等 ready 后再提交。
    // writeback_finish 是 CPU 给出的整段传输结束标志；writeback_done 只表示当前这一帧发完。
    input             writeback_en,       // CPU 提交一次发送请求，接收一次请求就发送一帧
    input             writeback_finish,   // 0=继续发地址或数据；1=发完成帧，优先于 writeback_sel 的低位
    input      [1:0]  writeback_sel,      // 高位：0=IO、1=Memory；低位：0=地址、1=数据
    input      [31:0] writeback_data,     // 地址或数据 word，接受请求时锁存；完成帧不使用此输入，四字节全部发 0
    output            writeback_ready,    // 为 1 表示可以接收下一份写回请求，复位和发送期间为 0
    output reg        writeback_done,     // 最后一个校验字节交给 UART_TX，且它恢复空闲后，拉高一拍

    // UART输出
    output     [7:0]  tx_data,            // 当前待交付的帧字节，连接 tx_data
    output            tx_valid,           // 当前字节有效，连接 tx_valid
    input             tx_ready            // 来自 tx_ready，表示它现在可以接收一个字节
);
    // 接收顺序：等第一个 AA -> 等第二个 AA -> 收 CMD -> 收四个数据字节 -> 收 SUM8。
    // 只有 IDLE 和 HEADER 会把 AA 当帧头；进入后面的状态后，AA 也按普通字节接收。
    localparam [2:0] IDLE = 3'd0, HEADER = 3'd1, COMMAND = 3'd2,
                     DATA = 3'd3, CHECK = 3'd4;
    reg [2:0] state, next_state;
    reg [1:0] byte_cnt;                    // DATA 状态使用，0~3 分别对应 D0~D3
    reg [7:0] command_buf;                 // 先存 CMD，等整帧校验通过后再拆给对外输出
    reg [31:0] data_buf;                   // 当前帧的临时数据，接收中途不会覆盖 data_out
    reg [7:0] checksum;                    // CMD 与已经收到的数据字节之和，超过 8bit 的进位舍弃
    wire command_valid;                    // CMD 中的位置和类型是否属于约定的组合
    wire payload_valid;                    // 完成帧的数据是否全零，其他帧不限制数据值

    // 高半字节和低半字节要一起检查。例如 21 是 Sys 的启动指令，31 就不是合法指令。
    // 这里列出的都是接收方向允许的命令；电脑软件需要按这些值打包。
    assign command_valid = (command_buf == 8'h21) || (command_buf == 8'h22) ||
                           (command_buf == 8'h24) ||                            // Sys：启动、选择新程序、关机

                           (command_buf == 8'h38) || (command_buf == 8'h30) ||  // IO：数据、完成

                           (command_buf == 8'h08) || (command_buf == 8'h00) ||  // 默认程序流：数据、完成

                           (command_buf == 8'h4A) || (command_buf == 8'h48) ||
                           (command_buf == 8'h40);                              // Memory：地址、数据、完成

    // 非完成帧直接通过这一项；完成帧则要求 data_buf 全零，不能把零数据误判成结束。
    assign payload_valid = (command_buf[3:0] != 4'h0) || (data_buf == 32'd0);

    /*===================== 接收状态转移 =====================*/
    // 正常接收时，没等到 data_valid 就停在当前状态，允许两个字节之间有间隔。
    // 这个组合逻辑只决定下一状态，字节暂存、校验和中断更新都在后面的时序逻辑中完成。
    always @(*) begin
        next_state = state;
        case (state)
            // 空闲时丢弃其他字节，直到收到第一个 AA。
            IDLE:       if (data_valid && data_in == 8'hAA) next_state = HEADER;

            // 下一个有效字节还必须是 AA；若不是，就回到 IDLE 重新找帧头。
            HEADER:     if (data_valid) next_state = (data_in == 8'hAA) ? COMMAND : IDLE;

            // 命令只占一字节，收到后就开始收四字节数据，是否合法留到 CHECK 判断。
            COMMAND:    if (data_valid) next_state = DATA;

            // byte_cnt 从 0 开始，等于 3 时收到的就是第四个数据字节 D3。
            DATA:       if (data_valid && byte_cnt == 2'd3) next_state = CHECK;

            // 再收一个校验字节，这一帧收齐；无论对错，都回到 IDLE 等下一帧。
            CHECK:      if (data_valid) next_state = IDLE;
            default: next_state = IDLE;
        endcase
    end

    always @(posedge clk or posedge rst) begin
        if (rst) state <= IDLE;
        else state <= next_state;
    end

    /*===================== 接收字节、交付结果与中断 =====================*/
    // data_buf 和 command_buf 用来保存还没有通过校验的帧，data_out 等输出只保存合法结果。
    // 这样接收下一帧或遇到坏帧时，后续逻辑仍能看到上一次正确收到的内容。
    always @(posedge clk or posedge rst) begin
        if (rst) begin
            // 寄存器复位
            byte_cnt <= 2'd0;
            command_buf <= 8'd0;
            data_buf <= 32'd0;
            checksum <= 8'd0;
            location <= 4'd0;
            command_type <= 4'd0;
            data_out <= 32'd0;

            // 中断信号复位
            irq_sys <= 1'b0;
            irq_input_word <= 1'b0;
            irq_input_done <= 1'b0;
            irq_program_word <= 1'b0;
            irq_program_done <= 1'b0;
            irq_mem_addr <= 1'b0;
            irq_mem_word <= 1'b0;
            irq_mem_done <= 1'b0;
            frame_error <= 1'b0;
        end
        else begin
            // 每拍先安排中断和错误信号归零，下面 CHECK 通过时再将对应中断置 1。
            // 因此中断只维持一拍；即使 data_valid 为 0、还在等字节，这些事件信号也会归零。
            // location、command_type、data_out 没有在这里清零，会保留到下一合法帧或复位。
            irq_sys <= 1'b0;
            irq_input_word <= 1'b0;
            irq_input_done <= 1'b0;
            irq_program_word <= 1'b0;
            irq_program_done <= 1'b0;
            irq_mem_addr <= 1'b0;
            irq_mem_word <= 1'b0;
            irq_mem_done <= 1'b0;
            frame_error <= 1'b0;

            if (data_valid) begin
                case (state)
                    COMMAND: begin
                        // 两个帧头之后的这一字节固定作为 CMD，即使命令值为 AA 或其他非法值也照收。
                        // 后面仍收完四字节数据和校验再报错，避免帧的位置错开，影响紧跟着的下一帧。
                        command_buf <= data_in;    // 留到 CHECK 时检查，并决定该拉高哪一路中断
                        data_buf <= 32'd0;         // 开始接收新 word，不带入上一帧的临时数据
                        byte_cnt <= 2'd0;          // 下一有效字节从 D0 开始放
                        checksum <= data_in;       // 校验先计入 CMD，两个 AA 帧头不参与累加
                    end
                    DATA: begin
                        // {byte_cnt, 3'b000} 等于 byte_cnt * 8，+: 8 表示从该位置起取 8bit。
                        // 所以 D0~D3 依次写入 [7:0]、[15:8]、[23:16]、[31:24]，组成一个小端 word。
                        data_buf[{byte_cnt, 3'b000} +: 8] <= data_in;
                        checksum <= checksum + data_in; // 寄存器只有 8bit，相加后自然只保留低 8bit
                        byte_cnt <= byte_cnt + 2'd1;     // 只有收到有效字节才计数，不按等待的时钟数计数
                    end
                    CHECK: begin
                        // 三项都通过才交付结果：校验相同、CMD 合法、完成帧的数据符合全零约定。
                        if (data_in == checksum && command_valid && payload_valid) begin
                            // 这个上升沿之后，三个共享输出和对应中断一起更新，数据与中断是对齐的。
                            // 中断归零后输出仍保留，但下一合法帧会覆盖它们，不能等到软件有空时才来读取。
                            location <= command_buf[7:4];
                            command_type <= command_buf[3:0];
                            data_out <= data_buf;
                            // Sys 三种指令共用 irq_sys，后续逻辑读取 command_type 再区分具体动作。
                            // 其余类别按“地址 / 数据 word / 传输完成”分别通知，不在这里执行对应操作。
                            case (command_buf)
                                8'h21, 8'h22, 8'h24: irq_sys <= 1'b1;
                                8'h38: irq_input_word <= 1'b1;
                                8'h30: irq_input_done <= 1'b1;
                                8'h08: irq_program_word <= 1'b1;
                                8'h00: irq_program_done <= 1'b1;
                                8'h4A: irq_mem_addr <= 1'b1;
                                8'h48: irq_mem_word <= 1'b1;
                                8'h40: irq_mem_done <= 1'b1;
                                default: begin end
                            endcase
                        end
                        // 坏帧只报错：保留上一次结果，八路中断维持本拍默认的 0。
                        else frame_error <= 1'b1;
                    end
                    // 等待帧头时不改临时数据和输出；状态机仍按上面的规则寻找两个 AA。
                    default: begin end
                endcase
            end
        end
    end

    /*===================== CPU 写回打包 =====================*/
    // writeback_finish 为 0 时，writeback_sel 到 CMD 的对应关系：
    // 00 -> 3A：写回 IO 地址；01 -> 38：写回 IO 数据；
    // 10 -> 4A：写回 Memory 地址；11 -> 48：写回 Memory 数据。
    // writeback_finish 为 1 时，优先发送完成帧：sel 高位为 0 发 30，为 1 发 40。
    // 此时 sel 低位和 writeback_data 都不使用，四个数据字节固定为 0，沿用接收方向的结束约定。
    // 无论是哪种帧，都要有 writeback_en 才提交；finish 单独拉高不会发帧，一次请求仍只发一帧。
    localparam [1:0] TX_IDLE = 2'd0, TX_SEND = 2'd1, TX_DRAIN = 2'd2;
    reg [1:0] tx_state, tx_next_state;
    reg [2:0] tx_byte_cnt;                 // 八个字节依次编号 0~7，只有 UART 接收后才加一
    reg [7:0] tx_command_buf;              // 本次写回的 CMD，请求接受后不再跟随 writeback_sel
    reg [31:0] tx_word_buf;                // 本次写回的整个 word，发送途中不再读取 CPU 输入
    reg [7:0] tx_checksum;                 // 只累加真正交给 UART 的 CMD 和四个数据字节
    wire [7:0] writeback_command;

    // 先看是否结束：结束就把类型设为 0；否则再按 sel 低位选择地址 A 或数据 8。
    // 目标位置始终由 sel 高位决定，IO 是 3，Memory 是 4。
    assign writeback_command = {writeback_sel[1] ? 4'h4 : 4'h3,
                                writeback_finish ? 4'h0 : (writeback_sel[0] ? 4'h8 : 4'hA)};
    assign writeback_ready = ~rst & (tx_state == TX_IDLE);
    assign tx_valid = ~rst & (tx_state == TX_SEND);

    // 发送顺序与接收格式一致：两个 AA、CMD、低字节到高字节的四个数据、SUM8。
    // 这些字节全部来自已锁存的寄存器，CPU 修改输入不会影响已经开始发送的帧。
    // UART 忙时 tx_byte_cnt 不变，所以当前字节和 valid 都会保持到 UART 愿意接收为止。
    assign tx_data = (tx_byte_cnt == 3'd0 || tx_byte_cnt == 3'd1) ? 8'hAA :
                     (tx_byte_cnt == 3'd2) ? tx_command_buf :
                     (tx_byte_cnt == 3'd3) ? tx_word_buf[7:0] :
                     (tx_byte_cnt == 3'd4) ? tx_word_buf[15:8] :
                     (tx_byte_cnt == 3'd5) ? tx_word_buf[23:16] :
                     (tx_byte_cnt == 3'd6) ? tx_word_buf[31:24] : tx_checksum;

    /*===================== 发送状态转移 =====================*/
    always @(*) begin
        tx_next_state = tx_state;
        case (tx_state)
            // IDLE 时 ready 为 1，接受请求的同一个上升沿锁存 CMD 和 word，随后开始发帧头。
            TX_IDLE: if (writeback_en) tx_next_state = TX_SEND;
            // SEND 时 tx_valid 为 1，ready 也为 1 才能交付最后一个校验字节。
            TX_SEND: if (tx_ready && tx_byte_cnt == 3'd7) tx_next_state = TX_DRAIN;
            // 已有 UART_TX 在发送期间将 ready 拉低，整字节发完后才恢复。
            // 等它处理完校验字节，再允许 CPU 提交下一帧；逐位发送过程由 UART_TX 自己处理。
            TX_DRAIN: if (tx_ready) tx_next_state = TX_IDLE;
            default: tx_next_state = TX_IDLE;
        endcase
    end

    always @(posedge clk or posedge rst) begin
        if (rst) tx_state <= TX_IDLE;
        else tx_state <= tx_next_state;
    end

    always @(posedge clk or posedge rst) begin
        if (rst) begin
            tx_byte_cnt <= 3'd0;
            tx_command_buf <= 8'd0;
            tx_word_buf <= 32'd0;
            tx_checksum <= 8'd0;
            writeback_done <= 1'b0;
        end
        else begin
            writeback_done <= 1'b0;         // 只在一帧真正发完时拉高一拍
            case (tx_state)
                TX_IDLE: begin
                    if (writeback_en) begin // 此时 writeback_ready 为 1，CPU 的请求被接收
                        tx_command_buf <= writeback_command;
                        // 接受请求时就把 finish 的结果锁存进 CMD 和 word，发送途中不再看 CPU 的 finish。
                        tx_word_buf <= writeback_finish ? 32'd0 : writeback_data;
                        tx_byte_cnt <= 3'd0;
                        tx_checksum <= 8'd0;
                    end
                end
                TX_SEND: begin
                    // 本状态的 tx_valid 为 1，tx_ready 也为 1 才表示当前字节已经交给 UART_TX。
                    // 等待 ready 的几百拍里不能重复累加，否则校验和就会把同一字节算很多次。
                    if (tx_valid && tx_ready) begin
                        if (tx_byte_cnt != 3'd7) tx_byte_cnt <= tx_byte_cnt + 3'd1;
                        if (tx_byte_cnt >= 3'd2 && tx_byte_cnt <= 3'd6)
                            tx_checksum <= tx_checksum + tx_data;
                        // 第 6 号字节 D3 被接收后，校验和已经算全，下一字节就可直接发送 SUM8。
                    end
                end
                TX_DRAIN: begin
                    // 外部 UART_TX 恢复 ready 后，本状态在随后检测到 ready 的上升沿报告完成。
                    // 此沿之后 writeback_done 和 writeback_ready 同时为 1，CPU 可准备下一帧。
                    if (tx_ready) writeback_done <= 1'b1;
                end
                default: begin end
            endcase
        end
    end
endmodule
