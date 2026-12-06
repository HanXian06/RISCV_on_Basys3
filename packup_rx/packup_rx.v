module packup_rx(
    input clk,//the same clk as uart_rx(?)
    input rst,
    input rx_valid,
    input [7:0] data,//provided by uart_rx
    output reg [9:0] addr_imem,
    output reg [12:0] addr_dmem,
    output reg [31:0] data_mem,
    output reg wr_imem, wr_dmem 
);
reg [2:0] state;
localparam IDLE = 3'b000, CMD = 3'b001, ADDR_IMEM = 3'b010, ADDR_DMEM = 3'b011, DATA = 3'b100, CHECK = 3'b101;
localparam SYNC = 8'hAA, CMD_IMEM = 8'h01, CMD_DMEM = 8'h02;
reg [7:0] cmd;
reg [10:0] checksum;//check the lower 8 bits(not include the sync byte)
reg addr_cnt;
reg [1:0] data_cnt;
always@(posedge clk or posedge rst)begin
    if(rst)begin
        state <= IDLE;
    end
    else begin
        if(!rx_valid) state <= state;//hold the state when rx_valid is low to avoid using the rx_data multiple times
        else begin
            case(state)
            IDLE: state <= (data == SYNC) ? CMD: IDLE;
            CMD: state <= (data == CMD_IMEM) ? ADDR_IMEM: (data == CMD_DMEM) ? ADDR_DMEM: IDLE;
            ADDR_IMEM: state <= (addr_cnt == 1'b1) ? DATA: ADDR_IMEM;
            ADDR_DMEM: state <= (addr_cnt == 1'b1) ? DATA: ADDR_DMEM;
            DATA: state <= (data_cnt == 2'b11) ? CHECK: DATA;
            CHECK: state <= IDLE;
            default: state <= IDLE;
            endcase
        end
    end
end
always@(posedge clk or posedge rst)begin
    if(rst)begin
        cmd <= 8'd0;
        checksum <= 11'd0;
        addr_cnt <= 1'b0;
        data_cnt <= 2'b0;
        addr_imem <= 10'd0;
        addr_dmem <= 13'd0;
        data_mem <= 32'd0;
        wr_imem <= 1'b0;
        wr_dmem <= 1'b0;
    end
    else begin
        wr_imem <= 1'b0;
        wr_dmem <= 1'b0;
        if(!rx_valid) begin
            cmd <= cmd;
            checksum <= checksum;
            addr_cnt <= addr_cnt;
            data_cnt <= data_cnt;
            addr_imem <= addr_imem;
            addr_dmem <= addr_dmem;
            data_mem <= data_mem;
        end
        else begin
        case(state)
        IDLE: begin
            checksum <= 11'd0;
            wr_imem <= 1'b0;
            wr_dmem <= 1'b0;
            addr_cnt <= 1'b0;
            data_cnt <= 2'b0;
        end
        CMD: begin
            cmd <= data;
            checksum <= checksum + data;
        end
        ADDR_IMEM: begin
            if(addr_cnt==1'b0) addr_imem <= {2'b0,data};
            else addr_imem <= {data[1:0],addr_imem[7:0]};
            addr_cnt <= addr_cnt + 1'b1;
            checksum <= checksum + data;
        end
        ADDR_DMEM: begin
            if(addr_cnt==1'b0) addr_dmem <= {5'b0,data};
            else addr_dmem <= {data[4:0],addr_dmem[7:0]};
            addr_cnt <= addr_cnt + 1'b1;
            checksum <= checksum + data;
        end 
        DATA: begin
            data_cnt <= data_cnt +3'd1;
            data_mem[{data_cnt,3'b000} +: 8] <= data;//receive data in little-endian format
            checksum <= checksum + data;
        end
        CHECK: begin
            if(cmd==CMD_IMEM) begin
                if(checksum[7:0]==data) wr_imem <= 1'b1;
                else wr_imem <= 1'b0;
            end
            else if(cmd==CMD_DMEM) begin
                if(checksum[7:0]==data) wr_dmem <= 1'b1;
                else wr_dmem <= 1'b0;
            end
            else begin
                wr_imem <= 1'b0;
                wr_dmem <= 1'b0;
            end
        end
        endcase
    end
    end
end
endmodule