`timescale 1ns / 1ps

module packup_tx #(
    // Retained for compatibility. UART_TX owns the serial bit timing.
    parameter CLK = 100_000_000,
    parameter BAUD = 1_000_000,
    parameter TOTAL_LENTH = 512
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
    localparam [12:0] RESULT_BASE = 13'h1e00;
    localparam [8:0] LAST_WORD = TOTAL_LENTH - 1;
    localparam VALID_LENGTH = (TOTAL_LENTH > 0) && (TOTAL_LENTH <= 512);

    localparam [2:0] WAIT_RUN     = 3'd0,
                     READ_FIRST   = 3'd1,
                     READ_SECOND  = 3'd2,
                     CAPTURE_WORD = 3'd3,
                     SEND_BYTE    = 3'd4,
                     DONE         = 3'd5;

    reg [2:0] state;
    reg [8:0] word_index;
    reg [1:0] byte_index;
    reg [31:0] word_buffer;

    assign dmem_en   = !rst && ((state == READ_FIRST) || (state == READ_SECOND));
    assign dmem_we   = 4'b0000;
    assign dmem_addr = RESULT_BASE + {4'b0, word_index};
    assign tx_valid  = !rst && (state == SEND_BYTE);
    assign tx_data   = word_buffer[{byte_index, 3'b000} +: 8];

    always @(posedge clk) begin
        if (rst) begin
            state       <= WAIT_RUN;
            word_index  <= 9'd0;
            byte_index  <= 2'd0;
            word_buffer <= 32'd0;
        end else begin
            case (state)
                WAIT_RUN: begin
                    if (run_finish && VALID_LENGTH)
                        state <= READ_FIRST;
                end
                READ_FIRST: state <= READ_SECOND;
                READ_SECOND: state <= CAPTURE_WORD;
                CAPTURE_WORD: begin
                    // DMEM A updates its output after the second enabled edge.
                    word_buffer <= dmem_read_data;
                    byte_index  <= 2'd0;
                    state       <= SEND_BYTE;
                end
                SEND_BYTE: begin
                    if (tx_ready) begin
                        if (byte_index != 2'd3) begin
                            byte_index <= byte_index + 2'd1;
                        end else if (word_index == LAST_WORD) begin
                            state <= DONE;
                        end else begin
                            word_index <= word_index + 9'd1;
                            state <= READ_FIRST;
                        end
                    end
                end
                // One dump per reset, even if run_finish stays asserted.
                DONE: state <= DONE;
                default: state <= WAIT_RUN;
            endcase
        end
    end
endmodule
