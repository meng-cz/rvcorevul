package Privilege;
import CoreTypes::*;

localparam u64_t S_WRITABLE = 64'hc6122;   // MXR SUM FS SPP SPIE SIE
localparam u64_t M_WRITABLE = 64'h7e79aa;  // also TSR TW TVM MPRV MPP MPIE MIE
localparam u64_t S_IRQS = 64'h222;
localparam u64_t ALL_IRQS = 64'haaa;
// Fixed IALIGN=16 precludes instruction-address-misaligned traps.
localparam u64_t DELEGATABLE_EXCEPTIONS = 64'hb3fe;
function automatic u64_t status_value(input CoreCsrs p, input logic supervisor);
    u64_t sd;
    u64_t xlen;
    sd = p.status[14:13] == 3 ? 64'd1 << 63 : 0;
    xlen = supervisor ? 64'd2 << 32 : 64'd10 << 32;
    return sd | xlen | (p.status & (supervisor ? S_WRITABLE : M_WRITABLE));
endfunction

function automatic u64_t vector_value(input u64_t value);
    return (value & 3) < 2 ? value : value & ~64'd3;
endfunction

function automatic void access_csr(input CoreSystemIn a, inout CoreSystemOut out);
    CoreCsrs p;
    u32_t addr;
    u32_t op;
    u32_t rs;
    logic write;
    logic illegal;
    u64_t old;
    u64_t pending;
    u32_t counter_mask;
    u64_t src;
    u64_t base;
    u64_t val;
    u64_t mask;
    u32_t mode;
    p = out.state;
    addr = a.inst >> 20;
    op = (a.inst >> 12) & 3;
    rs = (a.inst >> 15) & 31;
    write = op == 1 || rs != 0;
    illegal = ((addr >> 8) & 3) > p.mode || (write && (addr >> 10) == 3);
    old = 0;
    pending = p.mip | a.pins;
    if (addr >= 1 && addr <= 3) begin
        if (p.status[14:13] == 0) illegal = 1'b1;
        old = addr == 1 ? u64_t'(a.fcsr[4:0]) : addr == 2 ? u64_t'(a.fcsr[7:5]) : u64_t'(a.fcsr);
    end else if (addr == 32'h100) old = status_value(p, 1'b1);
    else if (addr == 32'h104) old = p.mie & p.mideleg;
    else if (addr == 32'h105) old = p.stvec;
    else if (addr == 32'h106) old = u64_t'(p.scounteren);
    else if (addr == 32'h10a) old = u64_t'(p.sfiom);
    else if (addr == 32'h140) old = p.sscratch;
    else if (addr == 32'h141) old = p.sepc;
    else if (addr == 32'h142) old = p.scause;
    else if (addr == 32'h143) old = p.stval;
    else if (addr == 32'h144) old = pending & p.mideleg;
    else if (addr == 32'h180) begin
        if (p.mode == 1 && p.status[20]) illegal = 1'b1;
        old = p.satp;
    end else if (addr == 32'h300) old = status_value(p, 1'b0);
    else if (addr == 32'h301) old = 64'h800000000014112d; // RV64IMAFDC, S, U
    else if (addr == 32'h302) old = p.medeleg;
    else if (addr == 32'h303) old = p.mideleg;
    else if (addr == 32'h304) old = p.mie;
    else if (addr == 32'h305) old = p.mtvec;
    else if (addr == 32'h306) old = u64_t'(p.mcounteren);
    else if (addr == 32'h30a) old = u64_t'(p.mfiom);
    else if (addr == 32'h340) old = p.mscratch;
    else if (addr == 32'h341) old = p.mepc;
    else if (addr == 32'h342) old = p.mcause;
    else if (addr == 32'h343) old = p.mtval;
    else if (addr == 32'h344) old = pending;
    else if (addr == 32'hb00) old = a.cycles;
    else if (addr == 32'hb02) old = a.retired;
    else if (addr >= 32'hc00 && addr <= 32'hc1f) begin
        counter_mask = 1 << (addr & 31);
        if (p.mode < 3 && (u32_t'(p.mcounteren) & counter_mask) == 0) illegal = 1'b1;
        if (p.mode == 0 && (u32_t'(p.scounteren) & counter_mask) == 0) illegal = 1'b1;
        if (addr == 32'hc00) old = a.cycles;
        else if (addr == 32'hc01) old = a.mtime;
        else if (addr == 32'hc02) old = a.retired;
        // HPM3..31 have no events and their counter-enable bits are zero.
    end else if (addr == 32'hf14) old = p.hartid;
    else if ((addr >= 32'hb03 && addr <= 32'hb1f) || (addr >= 32'h323 && addr <= 32'h33f) ||
               (addr >= 32'hf11 && addr <= 32'hf15) || addr == 32'h320) old = 0;
    else illegal = 1'b1;
    if (illegal) begin
        out.fault = CORE_ERR_ILLEGAL_INSTRUCTION;
        return;
    end
    out.result = old;
    if (!write) return;
    src = a.inst[14] ? u64_t'(rs) : a.source;
    // External SEIP participates in the CSR read but not the RMW feedback.
    base = addr == 32'h344 ? p.mip : old;
    val = op == 1 ? src : op == 2 ? base | src : base & ~src;
    if (addr >= 1 && addr <= 3) begin
        if (addr == 1) out.fcsr = {a.fcsr[7:5],val[4:0]};
        else if (addr == 2) out.fcsr = {val[2:0],a.fcsr[4:0]};
        else out.fcsr = val[7:0];
        p.status[14:13] = 3;
    end else if (addr == 32'h100) p.status = (p.status & ~u64_t'(S_WRITABLE)) | (val & S_WRITABLE);
    else if (addr == 32'h104) p.mie = (p.mie & ~p.mideleg) | (val & p.mideleg);
    else if (addr == 32'h105) p.stvec = vector_value(val);
    else if (addr == 32'h106) p.scounteren = {5'b0,val[2:0]};
    // The LSU already orders FENCE and atomics across both RAM and I/O.
    // With Sv39/Sv48 the two FIOM bits must still be writable independently.
    else if (addr == 32'h10a) p.sfiom = (val & 1) != 0;
    else if (addr == 32'h140) p.sscratch = val;
    else if (addr == 32'h141) p.sepc = val & ~64'd1;
    else if (addr == 32'h142) p.scause = val;
    else if (addr == 32'h143) p.stval = val;
    else if (addr == 32'h144) begin
        mask = p.mideleg & 2;
        p.mip = (p.mip & ~mask) | (val & mask);
    end else if (addr == 32'h180) begin
        // Unsupported MODE discards the entire write, including ASID and PPN.
        mode = {28'b0,val[63:60]};
        if (mode == 0) p.satp = 0;
        if (mode == 8 || mode == 9) p.satp = val;
    end else if (addr == 32'h300) begin
        p.status = val & M_WRITABLE;
        if (p.status[12:11] == 2) p.status &= ~64'h1800;
    end else if (addr == 32'h302) p.medeleg = val & DELEGATABLE_EXCEPTIONS;
    else if (addr == 32'h303) p.mideleg = val & S_IRQS;
    else if (addr == 32'h304) p.mie = val & ALL_IRQS;
    else if (addr == 32'h305) p.mtvec = vector_value(val);
    else if (addr == 32'h306) p.mcounteren = {5'b0,val[2:0]};
    else if (addr == 32'h30a) p.mfiom = (val & 1) != 0;
    else if (addr == 32'h340) p.mscratch = val;
    else if (addr == 32'h341) p.mepc = val & ~64'd1;
    else if (addr == 32'h342) p.mcause = val;
    else if (addr == 32'h343) p.mtval = val;
    else if (addr == 32'h344) p.mip = val & S_IRQS;
    else if (addr == 32'hb00) out.cycles = val;
    else if (addr == 32'hb02) out.retired = val - 1; // retirement adds one
    out.state = p;
    // Discard packets decoded with obsolete translation or permission state.
    if (addr == 32'h180 || addr == 32'h100 || addr == 32'h300) out.redirect = 1'b1;
endfunction

function automatic void system_op(input CoreSystemIn a, inout CoreSystemOut out);
    CoreCsrs p;
    u32_t x;
    p = out.state;
    x = a.inst;
    if ((x & 32'h3000) != 0) begin
        access_csr(a, out);
        return;
    end
    if (x == 32'h30200073 && p.mode == 3) begin
        p.mode = {6'b0,p.status[12:11]};
        p.status = (p.status & ~64'h1888) | ((p.status & 128) >> 4) | 128;
        if (p.mode != 3) p.status &= ~(64'd1 << 17);
        out.target = p.mepc;
        out.redirect = 1'b1;
    end else if (x == 32'h10200073 && (p.mode == 3 || (p.mode == 1 && !p.status[22]))) begin
        p.mode = {7'b0,p.status[8]};
        p.status = (p.status & ~64'h20122) | ((p.status & 32) >> 4) | 32;
        out.target = p.sepc;
        out.redirect = 1'b1;
    end else if ((x & 32'hfe007fff) == 32'h12000073 &&
               (p.mode == 3 || (p.mode == 1 && !p.status[20]))) begin
        // Over-fence every ASID and VA. The LSU has drained at this point.
        out.redirect = 1'b1;
    end else if (x == 32'h10500073 && (p.mode == 3 || (p.mode == 1 && !p.status[21]))) begin
        // A non-stalling implementation of WFI is permitted.
    end else out.fault = CORE_ERR_ILLEGAL_INSTRUCTION;
    out.state = p;
endfunction

function automatic u8_t cause_of(input u8_t fault, input u8_t mode);
    if (fault == CORE_ERR_ILLEGAL_INSTRUCTION) return 2;
    if (fault == CORE_ERR_INSTRUCTION_MISALIGNED) return 0;
    if (fault == CORE_ERR_LOAD_MISALIGNED) return 4;
    if (fault == CORE_ERR_STORE_MISALIGNED) return 6;
    if (fault == TRAP_BREAKPOINT) return 3;
    if (fault == TRAP_ECALL) return 8 + mode;
    if (fault == TRAP_I_ACCESS) return 1;
    if (fault == TRAP_L_ACCESS) return 5;
    if (fault == TRAP_S_ACCESS) return 7;
    return fault;
endfunction

function automatic void enter_trap(input CoreSystemIn a, inout CoreSystemOut out);
    CoreCsrs p;
    logic interrupt;
    u8_t code;
    u64_t cause;
    u64_t delegate;
    logic supervisor;
    u64_t tval;
    u64_t vector;
    p = out.state;
    interrupt = a.irq != 0;
    code = interrupt ? a.irq : cause_of(out.fault, p.mode);
    cause = {interrupt,55'b0,code};
    delegate = interrupt ? p.mideleg : p.medeleg;
    supervisor = p.mode < 3 && (delegate & (64'd1 << code)) != 0;
    tval = out.fault == CORE_ERR_ILLEGAL_INSTRUCTION ? {32'b0,a.raw} : a.value;
    if (out.fault == TRAP_BREAKPOINT) tval = a.pc;
    if (interrupt || out.fault == TRAP_ECALL) tval = 0;
    if (supervisor) begin
        p.sepc = a.pc & ~64'd1;
        p.scause = cause;
        p.stval = tval;
        p.status = (p.status & ~64'h122) | ((p.status & 2) << 4) | (u64_t'(p.mode) << 8);
        p.mode = 1;
    end else begin
        p.mepc = a.pc & ~64'd1;
        p.mcause = cause;
        p.mtval = tval;
        p.status = (p.status & ~64'h1888) | ((p.status & 8) << 4) | (u64_t'(p.mode) << 11);
        p.mode = 3;
    end
    vector = supervisor ? p.stvec : p.mtvec;
    out.target = (vector & ~64'd3) + ((interrupt && vector[0]) ? u64_t'(code) * 4 : 0);
    out.redirect = 1'b1;
    out.tval = tval;
    out.state = p;
endfunction

endpackage
