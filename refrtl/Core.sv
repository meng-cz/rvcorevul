// Single hart. Requests and responses are combinational within a
// cycle. A d_valid request remains stable until d_done, including AMO stores.
module Core import CoreTypes::*; import CoreOps::*; import Privilege::*; #(
    parameter u64_t RESET_PC = 0, HART_ID = 0,
    parameter u64_t RAM_BYTES = 131072, IO_BASE = 64'h10000000,
    parameter bit ENABLE_BRANCH_PREDICTOR = 1, COHERENT = 0
) (
    input logic clk, rst,
    input u64_t interrupts,
    output logic ipte_valid, dpte_valid,
    output u64_t ipte_addr, dpte_addr,
    input u64_t ipte_data, dpte_data,
    output logic i_valid,
    output u64_t i_addr,
    input logic i_done,
    input u32_t i_inst,
    output logic d_valid, d_write,
    output u64_t d_addr, d_wdata,
    output u8_t d_wmask,
    output CacheAccess l1d_op,
    input logic d_done,
    input u64_t d_rdata,

    output CoreStatus status,
    output CoreCsrs csrs,
    output BranchPredictorStats stats,
    output u64_t squashed,
    output u64_t x [32], f [32],
    output CoreMemWbStage commit
);
    u64_t pc, cycles, retired, mtime;
    u8_t fcsr, irq, remaining;
    CoreTrap trap;
    CoreIfIdStage head, tail, fetched;
    CoreIdExStage id, id_next;
    CoreExMemStage ex, issued, bypass;
    CoreMemWbStage wb, wb_next;
    CoreDecodedInst dec, d;
    CoreMemoryState mem, mem_next;
    CoreTranslate code_req, data_req;
    CorePhysical code_phys, data_phys, translated;
    CoreSystemIn action;
    CoreSystemOut transition;
    BranchPrediction prediction;
    BranchUpdate feedback;
    logic train, push, pop, flush, redirect, stall, transfer, active;
    logic waiting, wait_next, consumed, start_md, start_fp, fp_busy, fp_ready;
    u64_t lhs, rhs, frs1, frs2, frs3, md_value, wb_data, target;
    FpuResult fp_value;
    u16_t split_word;
    u32_t fetch_bits;
    logic split_needed, fetch_complete;
    assign commit = wb;
    assign d = id.dec;

    PageWalker #(RAM_BYTES, IO_BASE) iwalk(clk, rst, code_req, code_phys, ipte_valid, ipte_addr, ipte_data);
    PageWalker #(RAM_BYTES, IO_BASE) dwalk(clk, rst, data_req, translated, dpte_valid, dpte_addr, dpte_data);
    Predictor #(ENABLE_BRANCH_PREDICTOR) bpu(clk, rst, pc, prediction, train, feedback, stats);
    MulDiv mdu(clk, rst, start_md, d.word_op, d.muldiv_op, lhs, rhs, remaining, md_value);
    Fpu fpu(clk, rst, start_fp, d.inst, d.use_frs1 ? frs1 : lhs, frs2, frs3,
            transition.fcsr[7:5], fp_busy, fp_ready, fp_value);

    // WB is irrevocable even when MEM takes a trap on this edge.
    always_ff @(posedge clk) begin
        if (rst) begin
            for (int i = 0; i < 32; i++) begin
                x[i] <= 0;
                f[i] <= 0;
            end
        end else begin
            if (wb.valid && wb.writes_rd && wb.rd != 0) x[wb.rd] <= wb.wb_data;
            if (wb.valid && wb.writes_frd) f[wb.rd] <= wb.wb_data;
        end
    end

    // MEM. Interrupts may cancel a walk, but must wait for an accepted
    // transaction and both phases of a read-modify-write.
    wire [4:0] kind = ex.inst[31:27];
    wire lr = ex.atomic && kind == 2;
    wire sc = ex.atomic && kind == 3;
    wire rmw = ex.atomic && !lr && !sc;
    wire [63:0] pins = interrupts & 64'ha88;
    wire access_mem = active && (ex.is_load || ex.is_store || ex.atomic);
    wire [63:0] pa = mem.pending ? mem.pa : data_phys.pa;
    wire [5:0] shift = {pa[2:0],3'b0};
    wire fail_sc = sc && !(mem.reserved && mem.address == pa && mem.width == ex.mem_width);
    wire walking = access_mem && !mem.pending && !data_phys.ready;
    wire access_bus = access_mem && !walking && data_phys.fault == 0;
    assign irq = mem.pending ? 0 : interrupt_code(csrs, pins);
    assign active = ex.valid && !ex.error && irq == 0;
    always_comb begin
        data_req = core_translation(csrs, 0);
        data_req.valid = access_mem && !mem.pending;
        data_req.store = ex.is_store || (ex.atomic && !lr);
        data_req.va = ex.mem_addr;
    end
    // In a coherent cluster the arbiter owns reservations and executes an
    // entire AMO. Reject atomic MMIO before presenting a request to L1D.
    always_comb begin
        data_phys = translated;
        if (COHERENT && data_req.valid && translated.ready && translated.fault == 0 &&
            ex.atomic && translated.pa >= RAM_BYTES)
            data_phys.fault = lr ? TRAP_L_ACCESS : TRAP_S_ACCESS;
    end
    assign l1d_op = '{pa, ex.store_data, ex.mem_width, ex.is_store, ex.atomic, u8_t'(kind)};
    assign d_valid = access_bus && (COHERENT || !fail_sc);
    assign d_addr = pa & ~64'd7;
    assign d_write = ex.is_store || sc || mem.rmw;
    assign d_wmask = d_write ? u8_t'(((32'd1 << ex.mem_width) - 1) << pa[2:0]) : 0;
    assign d_wdata = (mem.rmw ? mem.updated : ex.store_data) << shift;
    always_comb begin
        mem_next = mem;
        stall = walking;
        wb_data = ex.result;
        if (access_bus) begin
            mem_next.pa = pa;
            if (COHERENT) begin
                stall = !d_done;
                wb_data = core_load_extend(d_rdata, ex.mem_width, ex.mem_unsigned);
                if (ex.is_float_mem && ex.mem_width == 4) wb_data[63:32] = '1;
            end else if (fail_sc) begin
                wb_data = 1;
                mem_next.reserved = 0;
            end else if (!d_done) stall = 1;
            else if (d_write) begin
                if (sc || pa[63:3] == mem.address[63:3]) mem_next.reserved = 0;
                wb_data = mem.rmw ? mem.original : 0;
                mem_next.rmw = 0;
            end else begin
                wb_data = core_load_extend(d_rdata >> shift, ex.mem_width, ex.mem_unsigned);
                if (ex.is_float_mem && ex.mem_width == 4) wb_data[63:32] = '1;
                if (lr) begin
                    mem_next.reserved = 1;
                    mem_next.address = pa;
                    mem_next.width = ex.mem_width;
                end else if (rmw) begin
                    mem_next.rmw = 1;
                    mem_next.original = wb_data;
                    mem_next.updated = amo_update(u32_t'(kind), wb_data, ex.store_data, ex.mem_width == 4);
                    stall = 1;
                end
            end
            mem_next.pending = stall;
        end
    end

    // Oldest PC wins when a trap interrupts a partly filled pipeline.
    always_comb begin
        action = '0;
        action.irq = irq;
        action.fault = ex.valid && irq == 0 ? (ex.error ? ex.error_code : data_phys.fault) : 0;
        action.system = active && ex.system;
        action.pc = ex.valid ? ex.pc : id.valid ? id.pc : head.valid ? head.pc : pc;
        action.inst = ex.inst;
        action.raw = ex.inst;
        action.value = data_phys.fault != 0 ? ex.mem_addr : ex.error_value;
        action.source = ex.source;
        action.pins = pins;
        action.cycles = cycles + 1;
        action.retired = retired + u64_t'(wb.valid);
        action.mtime = mtime + 1;
        action.fcsr = fcsr;
        transition = '0;
        transition.state = csrs;
        transition.target = action.pc + 4;
        transition.cycles = action.cycles;
        transition.retired = action.retired;
        transition.fcsr = fcsr;
        transition.fault = action.fault;
        if (action.system) system_op(action, transition);
        if (transition.fault != 0 || irq != 0) enter_trap(action, transition);
        transfer = active && !stall && transition.fault == 0;
        bypass = ex;
        if (ex.system) bypass.result = transfer ? transition.result : wb_data;
        wb_next = '0;
        if (transfer) begin
            transition.fcsr |= ex.fflags;
            if (ex.writes_frd || |ex.fflags) transition.state.status[14:13] = 3;
            wb_next = core_to_memwb(ex, ex.system ? transition.result : wb_data);
        end
        redirect = transition.redirect || (transfer && ex.fence_i);
    end

    // EX. Keep the forwarded operands in the held ID/EX slot. A flush drops
    // ownership, while the unit itself finishes and discards its response.
    always_comb begin
        lhs = core_forward_operand(id.rs1_value, d.use_rs1, d.rs1, bypass, wb);
        rhs = core_forward_operand(id.rs2_value, d.use_rs2, d.rs2, bypass, wb);
        frs1 = core_forward_foperand(id.frs1_value, d.use_frs1, d.rs1, bypass, wb);
        frs2 = core_forward_foperand(id.frs2_value, d.use_frs2, d.rs2, bypass, wb);
        frs3 = core_forward_foperand(id.frs3_value, d.use_frs3, d.frs3, bypass, wb);
    end
    always_comb begin
        logic fp_illegal;
        fp_illegal = ((d.is_fpu || d.is_float_mem) && transition.state.status[14:13] == 0) ||
                     (d.is_fpu && d.inst[14:12] == 7 && transition.fcsr[7:5] > 4);
        issued = core_execute(id, lhs, d.use_frs2 ? frs2 : rhs, fp_illegal);
        consumed = id.valid && !stall && !redirect;
        wait_next = waiting && !redirect;
        start_md = 0;
        start_fp = 0;
        if (consumed && !issued.error && (d.is_muldiv || d.is_fpu)) begin
            consumed = waiting && (d.is_fpu ? fp_ready : remaining == 1);
            if (consumed) begin
                issued.result = d.is_fpu ? fp_value.value : md_value;
                if (d.is_fpu) issued.fflags = fp_value.flags;
                wait_next = 0;
            end else if (!waiting) begin
                start_fp = d.is_fpu && !fp_busy;
                start_md = d.is_muldiv && remaining == 0;
                wait_next = start_fp || start_md;
            end
        end
        feedback = '0;
        feedback.pc = id.pc;
        feedback.target = d.is_jalr ? (lhs + d.imm) & ~64'd1 : id.pc + d.imm;
        feedback.predicted_hit = id.prediction_hit;
        feedback.predicted_next_pc = id.predicted_next_pc;
        feedback.conditional = d.is_branch;
        feedback.taken = d.is_jal || d.is_jalr || (d.is_branch && branch_taken(d.branch_op, lhs, rhs));
        feedback.actual_next_pc = feedback.taken ? feedback.target : id.pc + (id.raw[1:0] == 3 ? 4 : 2);
        train = consumed && !issued.error && (d.is_branch || d.is_jal || d.is_jalr);
        target = transition.redirect ? transition.target : ex.pc + 4;
        flush = redirect;
        if (consumed && !issued.error) begin
            target = feedback.actual_next_pc;
            flush = target != id.predicted_next_pc;
        end
    end

    // ID. A load or atomic read cannot forward to EX on the following cycle.
    always_comb begin
        logic int_dep, fp_dep, hazard;
        dec = '0;
        if (head.valid) dec = core_decode(head.inst[1:0] == 3 ? head.inst : expand_c(head.inst));
        int_dep = (d.is_load || core_atomic_op(d)) && d.writes_rd && d.rd != 0 &&
                  ((dec.use_rs1 && dec.rs1 == d.rd) || (dec.use_rs2 && dec.rs2 == d.rd));
        fp_dep = d.is_load && d.writes_frd &&
                 ((dec.use_frs1 && dec.rs1 == d.rd) || (dec.use_frs2 && dec.rs2 == d.rd) ||
                  (dec.use_frs3 && dec.frs3 == d.rd));
        hazard = id.valid && d.legal && (int_dep || fp_dep);
        pop = !stall && !flush && (!id.valid || consumed) && head.valid && !hazard;
        id_next = core_idex_invalid();
        if (!flush && (stall || (id.valid && !consumed))) begin
            id_next = id;
            id_next.rs1_value = lhs;
            id_next.rs2_value = rhs;
            id_next.frs1_value = frs1;
            id_next.frs2_value = frs2;
            id_next.frs3_value = frs3;
        end else if (pop) begin
            id_next.valid = 1;
            id_next.raw = head.inst;
            id_next.fetch_fault = head.fetch_fault;
            id_next.high_half = head.high_half;
            id_next.pc = head.pc;
            id_next.predicted_next_pc = head.predicted_next_pc;
            id_next.prediction_hit = head.prediction_hit;
            id_next.dec = dec;
            id_next.rs1_value = x[dec.rs1];
            id_next.rs2_value = x[dec.rs2];
            id_next.frs1_value = f[dec.rs1];
            id_next.frs2_value = f[dec.rs2];
            id_next.frs3_value = f[dec.frs3];
            if (wb.valid && wb.writes_rd && wb.rd != 0) begin
                if (dec.rs1 == wb.rd) id_next.rs1_value = wb.wb_data;
                if (dec.rs2 == wb.rd) id_next.rs2_value = wb.wb_data;
            end
            if (wb.valid && wb.writes_frd) begin
                if (dec.rs1 == wb.rd) id_next.frs1_value = wb.wb_data;
                if (dec.rs2 == wb.rd) id_next.frs2_value = wb.wb_data;
                if (dec.frs3 == wb.rd) id_next.frs3_value = wb.wb_data;
            end
        end
    end

    // IF. A full two-slot queue cannot accept a word on the dequeue edge.
    // A 32-bit instruction straddling words gets two independent translations.
    always_comb begin
        code_req = core_translation(transition.state, 1);
        code_req.valid = !flush && !tail.valid;
        code_req.va = pc + (split_word != 0 ? 2 : 0);
    end
    assign i_valid = code_req.valid && code_phys.ready && code_phys.fault == 0;
    assign i_addr = code_phys.pa & ~64'd3;
    always_comb begin
        logic compressed;
        fetch_bits = split_word != 0 ? {i_inst[15:0],split_word} :
                     code_req.va[1] ? {16'b0,i_inst[31:16]} : i_inst;
        compressed = code_phys.fault != 0 ? split_word == 0 : fetch_bits[1:0] != 3;
        fetch_complete = code_req.valid && code_phys.ready && (i_done || code_phys.fault != 0);
        split_needed = code_phys.fault == 0 && split_word == 0 && code_req.va[1] && !compressed;
        push = fetch_complete && !split_needed;
        fetched.valid = push;
        fetched.pc = pc;
        fetched.fetch_fault = code_phys.fault;
        fetched.high_half = split_word != 0;
        fetched.inst = code_phys.fault != 0 ? 0 : compressed ? {16'b0,fetch_bits[15:0]} : fetch_bits;
        fetched.predicted_next_pc = prediction.taken ? prediction.next_pc : pc + (compressed ? 2 : 4);
        fetched.prediction_hit = prediction.hit;
    end
    always_ff @(posedge clk) begin
        if (rst || flush) begin
            head <= '0;
            tail <= '0;
            pc <= rst ? RESET_PC : target;
            split_word <= 0;
            squashed <= rst ? 0 : squashed + u64_t'(head.valid) +
                        u64_t'(tail.valid) + u64_t'(redirect && id.valid);
        end else begin
            if (pop) begin
                head <= push ? fetched : tail;
                tail <= '0;
            end else if (push) begin
                if (head.valid) tail <= fetched;
                else head <= fetched;
            end
            if (push) begin
                pc <= fetched.predicted_next_pc;
                split_word <= 0;
            end else if (fetch_complete) split_word <= fetch_bits[15:0];
        end
    end
    always_ff @(posedge clk) begin
        if (rst) begin
            cycles <= 0;
            mtime <= 0;
            retired <= 0;
            trap <= '0;
            fcsr <= 0;
            csrs <= '{hartid:HART_ID, mode:8'd3, status:64'h2000, default:'0};
            mem <= '0;
            id <= core_idex_invalid();
            ex <= core_exmem_invalid();
            wb <= '0;
            waiting <= 0;
        end else begin
            cycles <= transition.cycles;
            mtime <= action.mtime;
            retired <= transition.retired;
            trap <= '{transition.fault, ex.pc, ex.inst, transition.tval};
            fcsr <= transition.fcsr;
            csrs <= transition.state;
            mem <= mem_next;
            id <= id_next;
            if (!stall) ex <= consumed ? issued : core_exmem_invalid();
            wb <= wb_next;
            waiting <= wait_next;
        end
    end
    always_comb begin
        status.cycle_count = cycles;
        status.instret_count = retired;
        status.next_fetch_pc = pc;
        status.if_id_valid = head.valid;
        status.id_ex_valid = id.valid;
        status.ex_mem_valid = ex.valid;
        status.mem_wb_valid = wb.valid;
        status.muldiv_busy = remaining != 0;
        status.muldiv_remaining = u32_t'(remaining);
        status.fpu_busy = fp_busy;
        status.fflags = fcsr & 31;
        status.frm = fcsr >> 5;
        status.error_pending = trap.code != 0;
        status.error_code = trap.code;
        status.error_pc = trap.pc;
        status.error_inst = trap.inst;
        status.error_value = trap.value;
    end
endmodule
