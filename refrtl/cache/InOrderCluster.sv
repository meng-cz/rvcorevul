// The RAM and MMIO ports are combinational. Stage full-line writes until
// the edge so concurrent page-table reads sample the pre-write image.
module InOrderCluster import CoreTypes::*; #(
    parameter int HARTS = 2, L1_SETS = 8, L2_SETS = 32,
    parameter u64_t RESET_PC = 0, RAM_BYTES = 131072, IO_BASE = 64'h10000000
) (
    input logic clk, rst,
    input u64_t interrupts [HARTS],
    output logic ipte_valid [HARTS], dpte_valid [HARTS],
    output u64_t ipte_addr [HARTS], dpte_addr [HARTS],
    input u64_t ipte_data [HARTS], dpte_data [HARTS],
    output logic backing_read, backing_write,
    output u64_t backing_base,
    input CacheLine backing_data,
    output CacheLine backing_updated,
    output logic device_valid,
    output CacheAccess device_op,
    input u64_t device_data,
    output CoherenceStats counts,
    output CoreStatus status [HARTS],
    output CoreCsrs csrs [HARTS],
    output BranchPredictorStats stats [HARTS],
    output u64_t squashed [HARTS],
    output u64_t x [HARTS][32], f [HARTS][32],
    output CoreMemWbStage commit [HARTS]
);
    logic i_valid [HARTS], i_done [HARTS], d_valid [HARTS], d_done [HARTS];
    u64_t i_addr [HARTS], i_bytes [HARTS], d_value [HARTS];
    CacheAccess d_op [HARTS];

    for (genvar h = 0; h < HARTS; ++h) begin : harts
        Core #(.HART_ID(h), .COHERENT(1), .RESET_PC(RESET_PC),
               .RAM_BYTES(RAM_BYTES), .IO_BASE(IO_BASE)) pipeline (
            .clk, .rst, .interrupts(interrupts[h]),
            .ipte_valid(ipte_valid[h]), .ipte_addr(ipte_addr[h]), .ipte_data(ipte_data[h]),
            .dpte_valid(dpte_valid[h]), .dpte_addr(dpte_addr[h]), .dpte_data(dpte_data[h]),
            .i_valid(i_valid[h]), .i_addr(i_addr[h]), .i_done(i_done[h]), .i_inst(i_bytes[h][31:0]),
            .d_valid(d_valid[h]), .l1d_op(d_op[h]), .d_done(d_done[h]), .d_rdata(d_value[h]),
            .d_addr(), .d_write(), .d_wdata(), .d_wmask(),
            .status(status[h]), .csrs(csrs[h]), .stats(stats[h]), .squashed(squashed[h]),
            .x(x[h]), .f(f[h]), .commit(commit[h])
        );
    end

    CoherentCache #(.HARTS(HARTS), .L1_SETS(L1_SETS), .L2_SETS(L2_SETS), .IO_BASE(IO_BASE)) cache (
        .clk, .rst, .i_valid, .d_valid, .i_addr, .d_op, .i_done, .d_done, .i_bytes, .d_value,
        .backing_read, .backing_write, .backing_base, .backing_data, .backing_updated,
        .device_valid, .device_op, .device_data, .stats(counts)
    );
endmodule
