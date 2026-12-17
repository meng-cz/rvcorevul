// Non-inclusive direct-mapped L2. Read and publish always refer to the
// same arbiter grant. A store miss fills and publishes at the same edge.
module SharedL2 import CoreTypes::*; #(
    parameter int SETS = 32
) (
    input logic clk, rst,
    input u64_t base,
    input logic refill, publish,
    input CacheLine updated,
    output logic hit, backing_read, backing_write,
    output CacheLine line,
    input CacheLine backing_data,
    output u64_t replacements
);
    localparam int IW = SETS > 1 ? $clog2(SETS) : 1;
    logic [SETS-1:0] valid;
    u64_t tags [SETS];
    CacheLine lines [SETS];
    wire [IW-1:0] idx = IW'((base >> 6) & (u64_t'(SETS)-1));

    assign hit = valid[idx] && tags[idx] == base;
    assign backing_read = refill && !hit;
    assign backing_write = publish;
    assign line = hit ? lines[idx] : backing_data;

    always_ff @(posedge clk) begin
        if (rst) begin
            valid <= '0;
            replacements <= 0;
        end else if (publish || backing_read) begin
            if (valid[idx] && !hit) replacements <= replacements + 1;
            valid[idx] <= 1;
            tags[idx] <= base;
            lines[idx] <= publish ? updated : backing_data;
        end
    end
endmodule
