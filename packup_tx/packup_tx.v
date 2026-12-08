`timescale 1ns / 1ps

module packup_tx #(
    parameter CLK = 100_000_000,
    parameter BAUD = 1_000_000                 // 串口位时序由UART_TX处理
)(
    input         clk,
    input         rst,
    input         run_finish,
    input  [31:0] dmem_read_data,
    input         read_req,
    input  [12:0] read_addr,
    input  [13:0] read_count,
    output        dmem_en,
    output [3:0]  dmem_we,
    output [12:0] dmem_addr,
    output [7:0]  tx_data,
    output        tx_valid,
    input         tx_ready
);

    localparam IDLE = 3'd0, WAIT_RUN = 3'd1, READ_FIRST = 3'd2, READ_SECOND = 3'd3, CAPTURE_WORD = 3'd4, SEND_BYTE = 3'd5, DONE = 3'd6;

    reg [2:0] state, next_state;
    reg finish_flag;                           // 记住完成事件，允许run_finish早于READ请求
    reg [12:0] addr;                           // 当前读取的字地址
    reg [13:0] word_cnt;                       // 剩余字数，包含当前字
    reg [31:0] data;                           // 保存当前字，发送期间保持不变
    reg [3:0] byte_cnt;                        // 一帧9Byte，依次为0~8
    reg [7:0] checksum;

    assign dmem_en = ~rst & ((state == READ_FIRST) || (state == READ_SECOND));
    assign dmem_we = 4'b0000;                  // 只读取，不写入DMEM
    assign dmem_addr = addr;
    assign tx_valid = ~rst & (state == SEND_BYTE);

    // AA | 05 | A0 A1 | D0 D1 D2 D3 | SUM8，地址和数据均低字节先发
    assign tx_data = (byte_cnt == 4'd0) ? 8'hAA :
                     (byte_cnt == 4'd1) ? 8'h05 :
                     (byte_cnt == 4'd2) ? addr[7:0] :
                     (byte_cnt == 4'd3) ? {3'b000, addr[12:8]} :
                     (byte_cnt == 4'd8) ? checksum :
                     dmem_read_data[{byte_cnt[1:0], 3'b000} +: 8];

    always @(*) begin
        case (state)
            IDLE: next_state = (read_req && read_count != 14'd0) ? WAIT_RUN : IDLE;
            WAIT_RUN: next_state = (finish_flag || run_finish) ? READ_FIRST : WAIT_RUN;
            READ_FIRST: next_state = READ_SECOND;
            READ_SECOND: next_state = CAPTURE_WORD;
            CAPTURE_WORD: next_state = SEND_BYTE;
            SEND_BYTE: begin
                if (tx_ready && byte_cnt == 4'd8)
                    next_state = (word_cnt == 14'd1) ? DONE : READ_FIRST;
                else next_state = SEND_BYTE;
            end
            DONE: next_state = DONE;           // 本轮读回结束，下一轮由rst重新开始
            default: next_state = IDLE;
        endcase
    end

    always @(posedge clk or posedge rst) begin
        if (rst) state <= IDLE;
        else state <= next_state;
    end

    always @(posedge clk or posedge rst) begin
        if (rst) begin
            finish_flag <= 1'b0;
            addr <= 13'd0;
            word_cnt <= 14'd0;
            data <= 32'd0;
            byte_cnt <= 4'd0;
            checksum <= 8'd0;
        end
        else begin
            if (run_finish) finish_flag <= 1'b1;
            case (state)
                IDLE: begin
                    if (read_req && read_count != 14'd0) begin
                        addr <= read_addr;     // 请求只保存一次，范围由packup_rx检查
                        word_cnt <= read_count;
                    end
                end
                CAPTURE_WORD: begin
                    byte_cnt <= 4'd0;
                    checksum <= 8'd0;
                end
                SEND_BYTE: begin
                    if (tx_ready) begin       // tx_valid此时为1，UART接收后才换下一个Byte
                        if (byte_cnt == 4'd8) begin
                            if (word_cnt != 14'd1) begin
                                addr <= addr + 13'd1;
                                word_cnt <= word_cnt - 14'd1;
                            end
                        end
                        else begin
                            byte_cnt <= byte_cnt + 4'd1;
                            // 不累加帧头AA，SUM8只包含命令、地址和4Byte数据
                            if (byte_cnt != 4'd0) checksum <= checksum + tx_data;
                        end
                    end
                end
            endcase
        end
    end
endmodule
