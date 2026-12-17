// Both lookups see the pre-edge contents, including same-set collisions.
module Predictor import CoreTypes::*; #(
    parameter bit ENABLE = 1
) (
    input logic clk, rst,
    input u64_t pc,
    output BranchPrediction prediction,
    input logic train,
    input BranchUpdate update_info,
    output BranchPredictorStats stats
);
    typedef struct packed {
        logic [62:0] tag;
        u64_t target;
        logic conditional;
        u2_t counter;
    } Entry;
    Entry btb [CORE_BTB_ENTRIES], old, trained;
    logic [CORE_BTB_ENTRIES-1:0] valid;
    localparam int IW = $clog2(CORE_BTB_ENTRIES);
    wire [IW-1:0] rd = pc[IW+1:2], wr = update_info.pc[IW+1:2];
    logic hit;

    always_comb begin
        prediction.hit = ENABLE && valid[rd] && btb[rd].tag == pc[63:1];
        prediction.taken = prediction.hit && (!btb[rd].conditional || btb[rd].counter[1]);
        prediction.next_pc = prediction.taken ? btb[rd].target : pc + 4;
        old = btb[wr];
        hit = valid[wr] && old.tag == update_info.pc[63:1];
        trained.tag = update_info.pc[63:1];
        trained.conditional = update_info.conditional;
        trained.target = hit && trained.conditional && !update_info.taken ?
                         old.target : update_info.target;
        trained.counter = 1;
        if (hit && old.conditional && trained.conditional)
            trained.counter = update_info.taken ?
                (old.counter == 3 ? 2'd3 : old.counter + 2'd1) :
                (old.counter == 0 ? 2'd0 : old.counter - 2'd1);
    end
    always_ff @(posedge clk) begin
        if (rst) begin
            stats <= '0;
            valid <= '0;
        end else if (train) begin
            stats.prediction_count <= stats.prediction_count + 1;
            if (update_info.actual_next_pc != update_info.predicted_next_pc)
                stats.misprediction_count <= stats.misprediction_count + 1;
            if (update_info.predicted_hit) stats.btb_hit_count <= stats.btb_hit_count + 1;
            if (ENABLE) begin
                btb[wr] <= trained;
                valid[wr] <= 1;
            end
        end
    end
endmodule
