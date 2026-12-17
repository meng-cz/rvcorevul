// One physical PTE read per cycle. Dropping valid cancels a speculative walk.
module PageWalker import CoreTypes::*; #(
    parameter u64_t RAM_BYTES = 131072, IO_BASE = 64'h10000000
) (
    input logic clk, rst,
    input CoreTranslate req,
    output CorePhysical phys,
    output logic pte_valid,
    output u64_t pte_addr,
    input u64_t pte_data
);
    typedef struct packed {
        logic active;
        u64_t va, satp, base;
        u2_t level;
    } Walk;
    Walk q, cursor, next_walk;
    logic translated, canonical;
    u8_t shift;
    u64_t offset, base;
    logic allowed;
    u8_t page_fault, access_fault;

    always_comb begin
        translated = req.valid && req.mode != 3 && req.satp[63:60] != 0;
        cursor = q;
        if (!q.active || q.va != req.va || q.satp != req.satp) begin
            cursor.va = req.va;
            cursor.satp = req.satp;
            cursor.base = {8'b0, req.satp[43:0], 12'b0};
            cursor.level = req.satp[63:60] == 9 ? 3 : 2;
        end
        canonical = req.satp[63:60] == 9 ? req.va[63:47] == {17{req.va[47]}}
                                         : req.va[63:38] == {26{req.va[38]}};
        shift = 12 + 9 * cursor.level;
        pte_addr = cursor.base | ((req.va >> shift) & 511) << 3;
        pte_valid = translated && canonical && pte_addr < RAM_BYTES;
    end

    always_comb begin
        next_walk = cursor;
        next_walk.active = 0;
        page_fault = req.fetch ? TRAP_I_PAGE : req.store ? TRAP_S_PAGE : TRAP_L_PAGE;
        access_fault = req.fetch ? TRAP_I_ACCESS : req.store ? TRAP_S_ACCESS : TRAP_L_ACCESS;
        offset = (64'b1 << shift) - 1;
        base = {8'b0, pte_data[53:10], 12'b0};
        allowed = pte_data[6] && (req.fetch ? pte_data[3] :
                  req.store ? pte_data[2] && pte_data[7] :
                  pte_data[1] || (req.mxr && pte_data[3]));
        if (req.mode == 0 && !pte_data[4]) allowed = 0;
        if (req.mode == 1 && pte_data[4] && (req.fetch || !req.sum)) allowed = 0;
        phys = '0;
        phys.ready = req.valid;
        phys.pa = req.va;
        if (translated) begin
            if (!canonical) phys.fault = page_fault;
            else if (!pte_valid) phys.fault = access_fault;
            else if (!pte_data[0] || pte_data[2:1] == 2 || |pte_data[63:54])
                phys.fault = page_fault;
            else if (!(pte_data[3] || pte_data[1])) begin
                if (cursor.level == 0 || |(pte_data & 64'hd0)) phys.fault = page_fault;
                else begin
                    next_walk.active = 1;
                    next_walk.base = base;
                    next_walk.level = cursor.level - 1;
                    phys.ready = 0;
                end
            end else if (|(base & offset) || !allowed) phys.fault = page_fault;
            else phys.pa = base | (req.va & offset);
        end
        if (phys.ready && phys.fault == 0 && phys.pa >= RAM_BYTES &&
            (req.fetch || (phys.pa & ~64'd7) != IO_BASE)) phys.fault = access_fault;
    end
    always_ff @(posedge clk) q <= rst ? '0 : next_walk;
endmodule
