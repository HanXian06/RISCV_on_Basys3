module tlb #(
    parameter TLB_SIZE = 9,
    parameter OS_SIZE = 5,
    parameter MMIO_PAGE = 5'd31
)(
    //global signals
    input clk,
    input rst,
    //signals for hit(MA)
    input en_ma,
    input [19:0] vpn_ma,
    input [4:0] asid,
    input w_r, //indicate whether read or write, 1 for write
    output reg [4:0] ppn_ma,
    output reg hit_ma,
    output reg [2:0] stop_hit_ma,
    //signals for hit(PC)
    input [19:0] vpn_pc,
    output reg [4:0] ppn_pc,
    output reg hit_pc,
    output reg miss_pc,
    output reg invalid_pc,
    output reg mmio_selected,
    //signals for write
    input [31:0] tlb_new,
    input [1:0] w_mode,
    output reg [31:0] tlb_old,
    output reg evicted //indicate that a real entry has been kicked out
);
    localparam FIFO_DEPTH = TLB_SIZE - OS_SIZE;
    localparam AGE_W = (FIFO_DEPTH > 1) ? $clog2(FIFO_DEPTH + 1) : 1;
    localparam [AGE_W-1:0] AGE_MAX = FIFO_DEPTH - 1; //the oldest age a live entry can reach
    localparam [AGE_W-1:0] AGE_EMPTY = FIFO_DEPTH;   //one step above AGE_MAX, marks a slot never filled
    reg [AGE_W-1:0] age [TLB_SIZE-1:OS_SIZE]; //only the FIFO_DEPTH slots use
    reg [31:0] tlb [TLB_SIZE-1:0];
    reg [31:0] tlb_to_be_checked,tlb_to_be_checked2;
    reg hit_to_be_checked,hit_to_be_checked2;

    localparam TLB_W = $clog2(TLB_SIZE+1);
    reg [TLB_W-1:0] hit_index,hit_index2;
    localparam stop_hit_ma_valid = 3'b001, stop_hit_ma_vpn = 3'b010, stop_hit_ma_ro = 3'b100, stop_hit_ma_none = 3'b000;
    localparam w_mode_none = 2'b00, w_mode_valid = 2'b01, w_mode_ro = 2'b10, w_mode_substitude = 2'b11;
    integer i,i2;

    //look up: scan the whole table, match asid and vpn first
    //a deleted entry is not free space, so a later fill can land on another slot and leave two
    //copies sharing the same asid/vpn. picking the first match would then be decided by slot
    //order alone. the two rules below make the choice independent of slot order:
    //  1 a live copy beats a deleted one
    //  2 among copies with the same valid bit the younger age wins
    //ma
    wire [TLB_SIZE-1:0] match_ma, match_pc;

    genvar g,h;

    generate
        for(g=0; g<TLB_SIZE; g=g+1) begin: lookup
            wire present;
            if(g<OS_SIZE)
                assign present = 1'b1;
            else
                assign present = (age[g] != AGE_EMPTY);

            assign match_ma[g] =
                present &&
                tlb[g][30:6] == {asid,vpn_ma};
            assign match_pc[g] =
                present &&
                tlb[g][30:6] == {asid,vpn_pc};
        end
    endgenerate

    wire [TLB_SIZE-1:0] win_ma, win_pc;

    generate
        for(g=0; g<TLB_SIZE; g=g+1) begin: select_entry
            wire [TLB_SIZE-1:0] better;
            for(h=0; h<TLB_SIZE; h=h+1) begin: compare
                if(h<OS_SIZE)
                    assign better[h] = !tlb[g][31];
                else if(g<OS_SIZE)
                    assign better[h] = tlb[h][31];
                else
                    assign better[h] =
                        (tlb[h][31] != tlb[g][31])
                        ? tlb[h][31]
                        : ((age[h] < age[g]) ||
                        ((h<g) && age[h] == age[g]));
            end

            assign win_ma[g] =
                match_ma[g] &&
                !(|(match_ma & better));
            assign win_pc[g] =
                match_pc[g] &&
                !(|(match_pc & better));
        end
    endgenerate

    always @(*) begin
        hit_to_be_checked = |match_ma;
        tlb_to_be_checked = 0;
        hit_index = 0;
        mmio_selected = 1'b0;

        for(i=0; i<TLB_SIZE; i=i+1) begin
            mmio_selected = mmio_selected |
                (win_ma[i] &&
                (tlb[i][5:1] == MMIO_PAGE));
            tlb_to_be_checked =
                tlb_to_be_checked |
                ({32{win_ma[i]}} & tlb[i]);
            hit_index =
                hit_index |
                ({TLB_W{win_ma[i]}} &
                i[TLB_W-1:0]);
        end
    end

    //output: three kinds of stop
    always @(*) begin
        ppn_ma = tlb_to_be_checked[5:1];

        hit_ma = 1'b0;
        stop_hit_ma = stop_hit_ma_none;

        if(en_ma) begin
            if(!hit_to_be_checked) begin
                stop_hit_ma = stop_hit_ma_vpn;
            end
            else if(!tlb_to_be_checked[31]) begin
                stop_hit_ma = stop_hit_ma_valid;
            end
            else if(w_r && tlb_to_be_checked[0]) begin
                stop_hit_ma = stop_hit_ma_ro;
            end
            else begin
                hit_ma = 1'b1;
            end
        end
    end

    //pc
    always @(*) begin
        hit_to_be_checked2 = |match_pc;
        tlb_to_be_checked2 = 0;
        hit_index2 = 0;
        hit_pc = 1'b0;
        for(i2=0; i2<TLB_SIZE; i2=i2+1) begin
            hit_pc = hit_pc | (match_pc[i2] && tlb[i2][31]);
            tlb_to_be_checked2 =
                tlb_to_be_checked2 |
                ({32{win_pc[i2]}} & tlb[i2]);
            hit_index2 =
                hit_index2 |
                ({TLB_W{win_pc[i2]}} &
                i2[TLB_W-1:0]);
        end
    end

    //output: two kinds of stop
    always @(*) begin
        ppn_pc = tlb_to_be_checked2[5:1];
        miss_pc = !hit_to_be_checked2;
        invalid_pc = hit_to_be_checked2 && !hit_pc;
    end

    //always pick the slot with the largest age or the first available if all ages are 0
    //a slot that has never been filled sits at AGE_EMPTY, which is above AGE_MAX,
    //so it is naturally the oldest and gets used first 
    reg [TLB_W-1:0] oldest_index;
    integer k;
    always @(*) begin
        oldest_index = OS_SIZE;
        for(k = OS_SIZE + 1; k < TLB_SIZE; k = k + 1) begin
            if(age[k] > age[oldest_index]) begin
                oldest_index = k[TLB_W-1:0];
            end
        end
    end

    //sequential: default values, age aging, write port
    integer j;
    always @(posedge clk or posedge rst) begin
        if(rst) begin
            //the former 4 lines be set certain value: 整个mem空间的前4page和最后1page
            tlb[0] <= 32'h8000_0000;
            tlb[1] <= 32'h8000_0042;
            tlb[2] <= 32'h8000_0084;
            tlb[3] <= 32'h8000_00C6;
            tlb[4] <= 32'h8000_07FE;
            for(j = OS_SIZE; j < TLB_SIZE; j = j + 1) begin
                tlb[j] <= 32'd0;
                age[j] <= AGE_EMPTY;
            end
            tlb_old <= 32'd0;
            evicted <= 1'b0;
        end
        else begin
            evicted <= 1'b0;

            //age aging: writing a new entry and hitting are exclusive
            //an untouched slot keeps AGE_EMPTY, so the first FIFO_DEPTH writes walk through the empty slots in order
            if(w_mode == w_mode_substitude) begin
                for(j = OS_SIZE; j < TLB_SIZE; j = j + 1) begin
                    if(j == oldest_index) begin
                        age[j] <= {AGE_W{1'b0}};
                    end
                    else if((age[j] != AGE_EMPTY)&&(age[j] != AGE_MAX)) begin
                        age[j] <= age[j] + 1'b1;
                    end
                end
            end
            //age aging: only a clean hit on a FIFO slot of a user process refreshes
            //a kernel lookup hits an OS slot, which must not disturb the user ages
            else if((hit_ma)&&(hit_index >= OS_SIZE)&&(asid != 5'd0)) begin
                for(j = OS_SIZE; j < TLB_SIZE; j = j + 1) begin
                    if(hit_index == j) begin
                        age[j] <= {AGE_W{1'b0}};
                    end
                    else if(age[j] < age[hit_index]) begin
                        age[j] <= age[j] + 1'b1;
                    end
                end
            end
            //ma matches first
            else if((hit_pc)&&(hit_index2 >= OS_SIZE)&&(asid != 5'd0)) begin
                for(j = OS_SIZE; j < TLB_SIZE; j = j + 1) begin
                    if(hit_index2 == j) begin
                        age[j] <= {AGE_W{1'b0}};
                    end
                    else if(age[j] < age[hit_index2]) begin
                        age[j] <= age[j] + 1'b1;
                    end
                end
            end

            case(w_mode)
                w_mode_valid: begin
                    for(j = OS_SIZE; j < TLB_SIZE; j = j + 1) begin
                        if((tlb[j][30:26] == tlb_new[30:26])&&(tlb[j][25:6] == tlb_new[25:6])&&(age[j] != AGE_EMPTY)) begin
                            tlb[j] <= {tlb_new[31], tlb[j][30:6], tlb_new[5:1], tlb[j][0]};
                        end
                    end
                end
                w_mode_ro: begin
                    for(j = OS_SIZE; j < TLB_SIZE; j = j + 1) begin
                        if((tlb[j][30:26] == tlb_new[30:26])&&(tlb[j][25:6] == tlb_new[25:6])&&(age[j] != AGE_EMPTY)) begin
                            tlb[j] <= {tlb[j][31:1], tlb_new[0]};
                        end
                    end
                end
                w_mode_substitude: begin
                    tlb_old <= tlb[oldest_index];
                    evicted <= (age[oldest_index] != AGE_EMPTY) ? tlb[oldest_index][31] : 1'b0; //only a valid entry counts as kicked out
                    tlb[oldest_index] <= tlb_new;
                end
            endcase
        end
    end

endmodule