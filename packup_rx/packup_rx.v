module packup_rx(
    input clk,//the same clk as uart_rx(?)
    input rst,
    input rx_valid,
    input [7:0] data,//provided by uart_rx
    output reg [9:0] addr_imem,
    output reg [12:0] addr_dmem,
    output reg [31:0] data_mem,
    output reg wr_imem, wr_dmem,
    output reg reset_cmd, run_cmd,
    output reg read_req,
    output reg [12:0] read_addr,
    output reg [13:0] read_count
);
reg [2:0] state;
localparam IDLE = 3'd0, CMD = 3'd1, ADDR = 3'd2, DATA = 3'd3, CHECK = 3'd4;
localparam SYNC = 8'hAA, CMD_IMEM = 8'h01, CMD_DMEM = 8'h02, CMD_RESET = 8'h03, CMD_RUN = 8'h04, CMD_READ = 8'h05;
reg [7:0] cmd;
reg [7:0] checksum;//only the lower 8 bits are compared, so 8 bits is enough
reg [2:0] byte_cnt;//0:SYNC 1:CMD 2~3:A0~A1 4~7:D0~D3 8:SUM8, one counter for the whole frame
reg [15:0] addr_i_d_r;
reg [15:0] read_count_pre;//lower 16 bits of the read count
reg count_hi_nz;//1 when D2/D3 of a READ frame is not zero, replaces the upper 16 bits
reg [15:0] idle_cnt;//rx timeout counter, cleared by every valid byte
always@(posedge clk or posedge rst)begin
    if(rst)begin
        state <= IDLE;
        idle_cnt <= 16'd0;
    end
    else if(rx_valid)begin
        idle_cnt <= 16'd0;//a new byte arrives, restart the timeout
        case(state)
        IDLE: state <= (data == SYNC) ? CMD: IDLE;
        CMD: state <= ADDR;
        ADDR: state <= (byte_cnt == 3'd3) ? DATA: ADDR;
        DATA: state <= (byte_cnt == 3'd7) ? CHECK: DATA;
        CHECK: state <= IDLE;
        default: state <= IDLE;
        endcase
    end
    else begin
        if(state == IDLE) idle_cnt <= 16'd0;//only count the timeout inside a frame
        else if(idle_cnt == 16'hFFFF)begin//timeout: drop the half frame, only the unpack state goes back to IDLE
            state <= IDLE;                //the number is decided by the baud rate and the clock frequency
            idle_cnt <= 16'd0;
        end
        else idle_cnt <= idle_cnt + 16'd1;
    end
end
always@(posedge clk or posedge rst)begin
    if(rst)begin
        cmd <= 8'd0;
        checksum <= 8'd0;
        byte_cnt <= 3'd0;
        addr_imem <= 10'd0;
        addr_dmem <= 13'd0;
        data_mem <= 32'd0;
        wr_imem <= 1'b0;
        wr_dmem <= 1'b0;
        reset_cmd <= 1'b0;
        run_cmd <= 1'b0;
        read_req <= 1'b0;
        read_addr <= 13'd0;
        read_count <= 14'd0;
        addr_i_d_r <= 16'd0;
        read_count_pre <= 16'd0;
        count_hi_nz <= 1'b0;
    end
    else begin
        wr_imem <= 1'b0;
        wr_dmem <= 1'b0;
        reset_cmd <= 1'b0;
        run_cmd <= 1'b0;
        read_req <= 1'b0;
        if(rx_valid)begin
        case(state)
        IDLE: begin
            checksum <= 8'd0;
            byte_cnt <= 3'd1;
            count_hi_nz <= 1'b0;
        end
        CMD: begin
            cmd <= data;
            checksum <= data;//first term of the SUM8, no adder needed
            byte_cnt <= 3'd2;
        end
        ADDR: begin
            addr_i_d_r[{byte_cnt[0],3'b000} +: 8] <= data;
            byte_cnt <= byte_cnt + 3'd1;
            checksum <= checksum + data;
        end
        DATA: begin
            if(cmd==CMD_READ)begin
                if(byte_cnt[1] == 1'b0) read_count_pre[{byte_cnt[0],3'b000} +: 8] <= data;//D0,D1 are the low 16 bits
                else if(data != 8'd0) count_hi_nz <= 1'b1;//D2,D3 must be zero
            end
            else data_mem[{byte_cnt[1:0],3'b000} +: 8] <= data;//receive data in little-endian format
            byte_cnt <= byte_cnt + 3'd1;
            checksum <= checksum + data;
        end
        CHECK: begin
            byte_cnt <= 3'd0;
            case(cmd)
            CMD_IMEM: begin
                if((checksum == data)&&(addr_i_d_r[15:10] == 6'd0))begin
                    wr_imem <= 1'b1;
                    addr_imem <= addr_i_d_r[9:0];
                end
            end
            CMD_DMEM: begin
                if((checksum == data)&&(addr_i_d_r[15:13] == 3'd0))begin
                    wr_dmem <= 1'b1;
                    addr_dmem <= addr_i_d_r[12:0];
                end
            end
            CMD_RESET: begin
                if((data_mem == 32'd0)&&(addr_i_d_r == 16'd0)&&(checksum == data)) reset_cmd <= 1'b1;
            end
            CMD_RUN: begin
                if((data_mem == 32'd0)&&(addr_i_d_r == 16'd0)&&(checksum == data)) run_cmd <= 1'b1;
            end
            CMD_READ: begin
                if((checksum == data)&&(addr_i_d_r[15:13] == 3'd0)&&(count_hi_nz == 1'b0)&&(read_count_pre != 16'd0)&&(read_count_pre <= (16'd8192 - addr_i_d_r[12:0])))begin
                    read_req <= 1'b1;
                    read_addr <= addr_i_d_r[12:0];
                    read_count <= read_count_pre[13:0];
                end
            end
            endcase
        end
        endcase
        end
    end
end
endmodule
