// Split private L1s. Instruction hits use a combinational lookup. Data
// operations serialize at the grant edge, even on a private-cache hit.
module CoherentCache import CoreTypes::*; import CoreOps::*; #(
    parameter int HARTS = 2, L1_SETS = 8, L2_SETS = 32,
    parameter u64_t IO_BASE = 64'h10000000
) (
    input logic clk, rst,
    input logic i_valid [HARTS], d_valid [HARTS],
    input u64_t i_addr [HARTS],
    input CacheAccess d_op [HARTS],
    output logic i_done [HARTS], d_done [HARTS],
    output u64_t i_bytes [HARTS], d_value [HARTS],

    output logic backing_read, backing_write,
    output u64_t backing_base,
    input CacheLine backing_data,
    output CacheLine backing_updated,
    output logic device_valid,
    output CacheAccess device_op,
    input u64_t device_data,
    output CoherenceStats stats
);
    localparam int PORTS = 2*HARTS;
    localparam int IW = L1_SETS > 1 ? $clog2(L1_SETS) : 1;
    localparam int HW = HARTS > 1 ? $clog2(HARTS) : 1;
    localparam int PW = $clog2(PORTS);
    typedef logic [IW-1:0] Index;
    typedef struct packed {
        logic valid;
        u64_t addr;
        u8_t width;
    } Reservation;

    function automatic Index index_of(input u64_t addr);
        return Index'((addr >> 6) & (u64_t'(L1_SETS)-1));
    endfunction
    function automatic u64_t word_at(input CacheLine line, input u64_t addr);
        // At the line boundary the upper bytes must be zero.
        return u64_t'(line >> {addr[5:0],3'b0});
    endfunction

    logic [L1_SETS-1:0] i_present [HARTS], d_present [HARTS];
    u64_t i_tag [HARTS][L1_SETS], d_tag [HARTS][L1_SETS];
    CacheLine instructions [HARTS][L1_SETS], data [HARTS][L1_SETS];
    Reservation reservation [HARTS];
    logic i_pending [HARTS], d_pending [HARTS];
    u64_t miss_addr [HARTS];
    CacheAccess pending_op [HARTS];
    logic [PW-1:0] first, chosen;
    logic [HW-1:0] owner;
    logic granted, contended, fetch;
    CacheAccess op;
    u64_t addr, base, response, old_word, updated_word, evictions;
    Index idx;
    logic lr, sc, amo, failed_sc, cached, refill, publish, l2_hit;
    logic invalidate_i [HARTS], invalidate_d [HARTS];
    u64_t invalidations;
    CacheLine l2_line, line;
    CoherenceStats counts;
    always_comb begin
        stats = counts;
        stats.replacements = evictions;
    end

    // A fetch can change its address before a previous miss returns. Only
    // the current tag match can finish it. Never bypass a same-edge refill.
    for (genvar h = 0; h < HARTS; ++h) begin : clients
        Index rd;
        assign rd = index_of(i_addr[h]);
        assign i_done[h] = i_present[h][rd] && i_tag[h][rd] == (i_addr[h] & ~64'd63);
        assign i_bytes[h] = i_done[h] ? word_at(instructions[h][rd], i_addr[h]) : 0;
        always_ff @(posedge clk) begin
            if (rst) begin
                i_pending[h] <= 0;
                d_pending[h] <= 0;
                d_done[h] <= 0;
                d_value[h] <= 0;
                miss_addr[h] <= 0;
                pending_op[h] <= '0;
            end else begin
                if (i_valid[h] && !i_done[h] && !i_pending[h]) begin
                    miss_addr[h] <= i_addr[h];
                    i_pending[h] <= 1;
                end
                if (d_valid[h] && d_done[h]) d_done[h] <= 0;
                else if (d_valid[h] && !d_pending[h]) begin
                    pending_op[h] <= d_op[h];
                    d_pending[h] <= 1;
                end
                if (granted && owner == HW'(h)) begin
                    if (fetch) i_pending[h] <= 0;
                    else begin
                        d_pending[h] <= 0;
                        d_done[h] <= 1;
                        d_value[h] <= response;
                    end
                end
            end
        end
    end

    // Scan the registered requests in order I0,D0,I1,D1,... . Contention
    // counts cycles with at least two candidates, including failed SCs.
    always_comb begin
        int port;
        granted = 0;
        contended = 0;
        chosen = 0;
        for (int n = 0; n < PORTS; n++) begin
            port = int'(first) + n;
            if (port >= PORTS) port -= PORTS;
            if (port[0] ? d_pending[port>>1] : i_pending[port>>1]) begin
                if (!granted) chosen = PW'(port);
                else contended = 1;
                granted = 1;
            end
        end
    end
    assign owner = HW'(chosen >> 1);
    assign fetch = !chosen[0];
    assign op = pending_op[owner];
    assign addr = fetch ? miss_addr[owner] : op.addr;
    assign base = addr & ~64'd63;
    assign idx = index_of(addr);
    assign lr = !fetch && op.atomic && op.kind == 2;
    assign sc = !fetch && op.atomic && op.kind == 3;
    assign amo = !fetch && op.atomic && !lr && !sc;
    assign failed_sc = sc && !(reservation[owner].valid && reservation[owner].addr == addr &&
                               reservation[owner].width == op.width);
    assign device_valid = granted && !failed_sc && !fetch && (addr & ~64'd7) == IO_BASE;
    assign device_op = op;
    assign cached = granted && !failed_sc && !device_valid;
    assign refill = cached && (fetch || !d_present[owner][idx] || d_tag[owner][idx] != base);
    assign publish = cached && !fetch && (op.store || sc || amo);
    assign backing_base = base;

    SharedL2 #(.SETS(L2_SETS)) l2 (
        .clk, .rst, .base, .refill, .publish, .updated(backing_updated),
        .hit(l2_hit), .backing_read, .backing_write, .line(l2_line),
        .backing_data, .replacements(evictions)
    );
    assign line = refill ? l2_line : data[owner][idx];
    assign old_word = word_at(line, addr);
    always_comb begin
        u64_t mask;
        logic [8:0] shift;
        shift = {addr[5:0],3'b0};
        mask = (64'd1 << (op.width * 8)) - 1;
        updated_word = op.data;
        if (amo) updated_word = amo_update(u32_t'(op.kind),
            op.width == 4 ? core_sign_extend_32(old_word) : old_word, op.data, op.width == 4);
        backing_updated = (line & ~(CacheLine'(mask) << shift)) |
                          ({448'b0,updated_word & mask} << shift);
        if (failed_sc) response = 1;
        else if (device_valid) response = device_data;
        else if (publish && !amo) response = 0;
        else response = old_word & mask;
    end

    always_comb begin
        invalidations = 0;
        for (int j = 0; j < HARTS; ++j) begin
            invalidate_i[j] = publish && i_present[j][idx] && i_tag[j][idx] == base;
            invalidate_d[j] = publish && owner != HW'(j) && d_present[j][idx] && d_tag[j][idx] == base;
            invalidations += u64_t'(invalidate_i[j]) + u64_t'(invalidate_d[j]);
        end
    end
    for (genvar j = 0; j < HARTS; ++j) begin : copies
        always_ff @(posedge clk) begin
            if (rst) begin
                i_present[j] <= '0;
                d_present[j] <= '0;
                reservation[j] <= '0;
            end else begin
                // Replacements do not revoke LR. All stores to a reserved
                // doubleword do, including a store of the original bytes.
                if ((granted && owner == HW'(j) && sc) ||
                    (publish && reservation[j].addr[63:3] == addr[63:3]))
                    reservation[j].valid <= 0;
                if (invalidate_i[j]) i_present[j][idx] <= 0;
                if (invalidate_d[j]) d_present[j][idx] <= 0;
                if (cached && owner == HW'(j)) begin
                    if (fetch) begin
                        i_present[j][idx] <= 1;
                        i_tag[j][idx] <= base;
                        instructions[j][idx] <= line;
                    end else begin
                        d_present[j][idx] <= 1;
                        d_tag[j][idx] <= base;
                        data[j][idx] <= publish ? backing_updated : line;
                        if (lr) reservation[j] <= '{1'b1,addr,op.width};
                    end
                end
            end
        end
    end
    always_ff @(posedge clk) begin
        if (rst) begin
            first <= 0;
            counts <= '0;
        end else if (granted) begin
            first <= chosen == PW'(PORTS-1) ? 0 : chosen + 1'b1;
            if (contended) counts.contention <= counts.contention + 1;
            if (failed_sc) counts.sc_fail <= counts.sc_fail + 1;
            if (cached) begin
                if (refill) begin
                    if (l2_hit) counts.l2_hits <= counts.l2_hits + 1;
                    else counts.l2_misses <= counts.l2_misses + 1;
                    if (fetch) counts.i_fills <= counts.i_fills + 1;
                    else counts.d_misses <= counts.d_misses + 1;
                end else counts.d_hits <= counts.d_hits + 1;
                if (publish) begin
                    counts.writes <= counts.writes + 1;
                    counts.invalidations <= counts.invalidations + invalidations;
                    if (sc) counts.sc_success <= counts.sc_success + 1;
                    if (amo) counts.amo <= counts.amo + 1;
                end
            end
        end
    end
endmodule
