`timescale 1ns / 1ps

module top_module #(
    parameter CLK = 100_000_000,
    parameter BAUD = 12_000_000
)(
    input  clk,
    input  rst_raw,
    input  rx_in,
    output tx_out
);
    wire [7:0] rx_data;
    wire       rx_valid;
    wire [7:0] tx_data;
    wire       tx_valid;
    wire       tx_ready;

    wire [14:0]  addr_imem;
    wire [14:0] addr_dmem;
    wire [31:0] data_mem;
    wire        wr_imem;
    wire        wr_dmem;
    wire        reset_cmd;
    wire        run_cmd;
    wire        read_req;
    wire [14:0] read_addr;
    wire [15:0] read_count;

    reg         cpu_running;
    wire        session_rst;
    wire        run_finish;
    wire        load_dmem;
    wire        dump_dmem_en;
    wire [3:0]  dump_dmem_we;
    wire [14:0] dump_dmem_addr;
    wire [31:0] dmem_read_data;

    // Hold the CPU in reset while the host preloads IMEM and DMEM.
    assign session_rst = rst | reset_cmd;

    always @(posedge clk or posedge rst) begin
        if (rst)
            cpu_running <= 1'b0;
        else if (reset_cmd)
            cpu_running <= 1'b0;
        else if (run_cmd)
            cpu_running <= 1'b1;
    end

    // DMEM port A belongs to the loader before RUN and to the dumper after RUN.
    assign load_dmem = wr_dmem && !session_rst;

    rst_sync U_rst (
        .clk(clk),
        .rst_in(rst_raw),
        .rst_out(rst)
    );

    UART_RX #(
        .CLK(CLK),
        .BAUD(BAUD)
    ) u_uart_rx (
        .clk(clk),
        .rst(rst),
        .rx_in(rx_in),
        .rx_data(rx_data),
        .rx_valid(rx_valid)
    );

    packup_rx u_packup_rx (
        .clk(clk),
        .rst(rst),
        .rx_valid(rx_valid),
        .data(rx_data),
        .addr_imem(addr_imem),
        .addr_dmem(addr_dmem),
        .data_mem(data_mem),
        .wr_imem(wr_imem),
        .wr_dmem(wr_dmem),
        .reset_cmd(reset_cmd),
        .run_cmd(run_cmd),
        .read_req(read_req),
        .read_addr(read_addr),
        .read_count(read_count)
    );

    cpu u_cpu (
        .clk(clk),
        .rst(session_rst || !cpu_running),
        .imem_we(!session_rst && !cpu_running && wr_imem),
        .imem_write_addr(addr_imem),
        .imem_write_data(data_mem),
        .dmem_en(cpu_running ? dump_dmem_en : load_dmem),
        .dmem_we(cpu_running ? dump_dmem_we : {4{load_dmem}}),
        .dmem_addr(cpu_running ? dump_dmem_addr : addr_dmem),
        .dmem_write_data(data_mem),
        .dmem_read_data(dmem_read_data),
        .run_finish(run_finish)
    );

    packup_tx u_packup_tx (
        .clk(clk),
        .rst(session_rst),
        .run_finish(cpu_running && run_finish),
        .dmem_read_data(dmem_read_data),
        .read_req(read_req),
        .read_addr(read_addr),
        .read_count(read_count),
        .dmem_en(dump_dmem_en),
        .dmem_we(dump_dmem_we),
        .dmem_addr(dump_dmem_addr),
        .tx_data(tx_data),
        .tx_valid(tx_valid),
        .tx_ready(tx_ready)
    );

    UART_TX #(
        .CLK(CLK),
        .BAUD(BAUD)
    ) u_uart_tx (
        .clk(clk),
        .rst(rst),
        .tx_data(tx_data),
        .tx_valid(tx_valid),
        .tx_ready(tx_ready),
        .tx_out(tx_out)
    );
endmodule
