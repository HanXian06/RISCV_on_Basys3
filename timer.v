module timer #(
    parameter cnt_max = 9999, // 0.1ms for 100MHz clock
    parameter cnt_width = 14
)(
    input clk,
    input rst,
    input en,
    input clr, // clear signal to reset the timer and pull down the timer_up signal
    output reg timer_up
);
reg [cnt_width-1:0] cnt;
always @(posedge clk or posedge rst) begin
    if(rst) begin
        timer_up <= 0;
        cnt <= 0;   
    end else if(clr) begin // higher priority than en
        timer_up <= 0;
        cnt <= 0;
    end else if(en) begin
        if(cnt == cnt_max) begin
            timer_up <= 1;
            cnt <= cnt;
        end else begin
            cnt <= cnt + 1'b1;
        end
    end
end
endmodule