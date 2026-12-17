package CoreOps;
import CoreTypes::*;

function automatic logic core_atomic_op(input CoreDecodedInst d);
    return d.inst[6:0] == 7'h2f;
endfunction

function automatic u64_t core_sign_extend(input u64_t value, input u32_t bits);
    u64_t mask;
    u64_t sign;
    mask = (64'd1 << bits) - 64'd1;
    sign = 64'd1 << (bits - 1);
    value &= mask;
    return ((value & sign) != 64'd0) ? (value | ~mask) : value;
endfunction

function automatic u64_t core_sign_extend_32(input u64_t value);
    return {{32{value[31]}},value[31:0]};
endfunction

function automatic CoreDecodedInst core_decoded_default(input u32_t inst);
    CoreDecodedInst d;
    d = '0;
    d.legal = 1'b1;
    d.rd = inst[11:7];
    d.rs1 = inst[19:15];
    d.rs2 = inst[24:20];
    d.frs3 = inst[31:27];
    d.mem_width = 8;
    d.inst = inst;
    return d;
endfunction

function automatic logic core_valid_fp_rm(input u3_t rm);
    return rm <= 4 || rm == 7;
endfunction

function automatic CoreDecodedInst core_decode(input u32_t inst);
    CoreDecodedInst d;
    u7_t opcode;
    u3_t funct3;
    u7_t funct7;
    u6_t funct6;
    u64_t imm;
    u2_t fmt;
    u5_t operation;
    logic fp_format;
    u5_t rs2_field;
    logic conversion_pair;
    u32_t f;
    u32_t kind;
    d = core_decoded_default(inst);
    opcode = inst[6:0];
    funct3 = inst[14:12];
    funct7 = inst[31:25];
    funct6 = inst[31:26];
    if (opcode == 7'h37) begin
        d.is_lui = 1'b1;
        d.writes_rd = 1'b1;
        d.imm = {{32{inst[31]}},inst[31:12],12'b0};
    end else if (opcode == 7'h17) begin
        d.is_auipc = 1'b1;
        d.writes_rd = 1'b1;
        d.imm = {{32{inst[31]}},inst[31:12],12'b0};
    end else if (opcode == 7'h6f) begin
        imm = {{43{inst[31]}},inst[31],inst[19:12],inst[20],inst[30:21],1'b0};
        d.is_jal = 1'b1;
        d.writes_rd = 1'b1;
        d.imm = imm;
    end else if (opcode == 7'h67 && funct3 == 0) begin
        d.is_jalr = 1'b1;
        d.writes_rd = 1'b1;
        d.use_rs1 = 1'b1;
        d.imm = {{52{inst[31]}},inst[31:20]};
    end else if (opcode == 7'h63) begin
        imm = {{51{inst[31]}},inst[31],inst[7],inst[30:25],inst[11:8],1'b0};
        d.is_branch = 1'b1;
        d.use_rs1 = 1'b1;
        d.use_rs2 = 1'b1;
        d.imm = imm;
        if (funct3 == 0) d.branch_op = CORE_BR_EQ;
        else if (funct3 == 1) d.branch_op = CORE_BR_NE;
        else if (funct3 == 4) d.branch_op = CORE_BR_LT;
        else if (funct3 == 5) d.branch_op = CORE_BR_GE;
        else if (funct3 == 6) d.branch_op = CORE_BR_LTU;
        else if (funct3 == 7) d.branch_op = CORE_BR_GEU;
        else d.legal = 1'b0;
    end else if (opcode == 7'h07) begin
        d.is_load = 1'b1;
        d.is_float_mem = 1'b1;
        d.writes_frd = 1'b1;
        d.use_rs1 = 1'b1;
        d.imm = {{52{inst[31]}},inst[31:20]};
        if (funct3 == 2) d.mem_width = 4;
        else if (funct3 == 3) d.mem_width = 8;
        else d.legal = 1'b0;
    end else if (opcode == 7'h27) begin
        imm = {{52{inst[31]}},inst[31:25],inst[11:7]};
        d.is_store = 1'b1;
        d.is_float_mem = 1'b1;
        d.use_rs1 = 1'b1;
        d.use_frs2 = 1'b1;
        d.imm = imm;
        if (funct3 == 2) d.mem_width = 4;
        else if (funct3 == 3) d.mem_width = 8;
        else d.legal = 1'b0;
    end else if (opcode == 7'h43 || opcode == 7'h47 ||
               opcode == 7'h4b || opcode == 7'h4f) begin
        fmt = inst[26:25];
        d.is_fpu = 1'b1;
        d.writes_frd = 1'b1;
        d.use_frs1 = 1'b1;
        d.use_frs2 = 1'b1;
        d.use_frs3 = 1'b1;
        if ((fmt != 0 && fmt != 1) || !core_valid_fp_rm(funct3)) d.legal = 1'b0;
    end else if (opcode == 7'h53) begin
        operation = funct7[6:2];
        fmt = funct7[1:0];
        fp_format = fmt == 0 || fmt == 1;
        rs2_field = inst[24:20];
        d.is_fpu = 1'b1;
        if (!fp_format) begin
            d.legal = 1'b0;
        end else if (operation <= 3) begin
            d.writes_frd = 1'b1;
            d.use_frs1 = 1'b1;
            d.use_frs2 = 1'b1;
            if (!core_valid_fp_rm(funct3)) d.legal = 1'b0;
        end else if (operation == 5'h0b) begin
            d.writes_frd = 1'b1;
            d.use_frs1 = 1'b1;
            if (rs2_field != 0 || !core_valid_fp_rm(funct3)) d.legal = 1'b0;
        end else if (operation == 5'h04) begin
            d.writes_frd = 1'b1;
            d.use_frs1 = 1'b1;
            d.use_frs2 = 1'b1;
            if (funct3 > 2) d.legal = 1'b0;
        end else if (operation == 5'h05) begin
            d.writes_frd = 1'b1;
            d.use_frs1 = 1'b1;
            d.use_frs2 = 1'b1;
            if (funct3 > 1) d.legal = 1'b0;
        end else if (operation == 5'h08) begin
            d.writes_frd = 1'b1;
            d.use_frs1 = 1'b1;
            conversion_pair = (funct7 == 7'h20 && rs2_field == 1) ||
                                   (funct7 == 7'h21 && rs2_field == 0);
            if (!conversion_pair || !core_valid_fp_rm(funct3)) d.legal = 1'b0;
        end else if (operation == 5'h14) begin
            d.writes_rd = 1'b1;
            d.use_frs1 = 1'b1;
            d.use_frs2 = 1'b1;
            if (funct3 > 2) d.legal = 1'b0;
        end else if (operation == 5'h18) begin
            d.writes_rd = 1'b1;
            d.use_frs1 = 1'b1;
            if (rs2_field > 3 || !core_valid_fp_rm(funct3)) d.legal = 1'b0;
        end else if (operation == 5'h1a) begin
            d.writes_frd = 1'b1;
            d.use_rs1 = 1'b1;
            if (rs2_field > 3 || !core_valid_fp_rm(funct3)) d.legal = 1'b0;
        end else if (operation == 5'h1c) begin
            d.writes_rd = 1'b1;
            d.use_frs1 = 1'b1;
            if (rs2_field != 0 || funct3 > 1) d.legal = 1'b0;
        end else if (operation == 5'h1e) begin
            d.writes_frd = 1'b1;
            d.use_rs1 = 1'b1;
            if (rs2_field != 0 || funct3 != 0) d.legal = 1'b0;
        end else begin
            d.legal = 1'b0;
        end
    end else if (opcode == 7'h03) begin
        d.is_load = 1'b1;
        d.writes_rd = 1'b1;
        d.use_rs1 = 1'b1;
        d.imm = {{52{inst[31]}},inst[31:20]};
        if (funct3 == 0) d.mem_width = 1;
        else if (funct3 == 1) d.mem_width = 2;
        else if (funct3 == 2) d.mem_width = 4;
        else if (funct3 == 3) d.mem_width = 8;
        else if (funct3 == 4) begin d.mem_width = 1; d.mem_unsigned = 1'b1; end
        else if (funct3 == 5) begin d.mem_width = 2; d.mem_unsigned = 1'b1; end
        else if (funct3 == 6) begin d.mem_width = 4; d.mem_unsigned = 1'b1; end
        else d.legal = 1'b0;
    end else if (opcode == 7'h23) begin
        imm = {{52{inst[31]}},inst[31:25],inst[11:7]};
        d.is_store = 1'b1;
        d.use_rs1 = 1'b1;
        d.use_rs2 = 1'b1;
        d.imm = imm;
        if (funct3 == 0) d.mem_width = 1;
        else if (funct3 == 1) d.mem_width = 2;
        else if (funct3 == 2) d.mem_width = 4;
        else if (funct3 == 3) d.mem_width = 8;
        else d.legal = 1'b0;
    end else if (opcode == 7'h13) begin
        d.writes_rd = 1'b1;
        d.use_rs1 = 1'b1;
        d.use_imm = 1'b1;
        d.imm = {{52{inst[31]}},inst[31:20]};
        if (funct3 == 0) d.alu_op = CORE_ALU_ADD;
        else if (funct3 == 2) d.alu_op = CORE_ALU_SLT;
        else if (funct3 == 3) d.alu_op = CORE_ALU_SLTU;
        else if (funct3 == 4) d.alu_op = CORE_ALU_XOR;
        else if (funct3 == 6) d.alu_op = CORE_ALU_OR;
        else if (funct3 == 7) d.alu_op = CORE_ALU_AND;
        else if (funct3 == 1 && funct6 == 0) begin
            d.alu_op = CORE_ALU_SLL;
            d.imm = {58'b0,inst[25:20]};
        end else if (funct3 == 5 && funct6 == 0) begin
            d.alu_op = CORE_ALU_SRL;
            d.imm = {58'b0,inst[25:20]};
        end else if (funct3 == 5 && funct6 == 6'h10) begin
            d.alu_op = CORE_ALU_SRA;
            d.imm = {58'b0,inst[25:20]};
        end else d.legal = 1'b0;
    end else if (opcode == 7'h1b) begin
        d.writes_rd = 1'b1;
        d.use_rs1 = 1'b1;
        d.use_imm = 1'b1;
        d.word_op = 1'b1;
        d.imm = {{52{inst[31]}},inst[31:20]};
        if (funct3 == 0) d.alu_op = CORE_ALU_ADD;
        else if (funct3 == 1 && funct7 == 0) begin
            d.alu_op = CORE_ALU_SLL;
            d.imm = {59'b0,inst[24:20]};
        end else if (funct3 == 5 && funct7 == 0) begin
            d.alu_op = CORE_ALU_SRL;
            d.imm = {59'b0,inst[24:20]};
        end else if (funct3 == 5 && funct7 == 7'h20) begin
            d.alu_op = CORE_ALU_SRA;
            d.imm = {59'b0,inst[24:20]};
        end else d.legal = 1'b0;
    end else if (opcode == 7'h33 || opcode == 7'h3b) begin
        d.writes_rd = 1'b1;
        d.use_rs1 = 1'b1;
        d.use_rs2 = 1'b1;
        d.word_op = (opcode == 7'h3b);
        if (funct7 == 7'h00) begin
            if (funct3 == 0) d.alu_op = CORE_ALU_ADD;
            else if (funct3 == 1) d.alu_op = CORE_ALU_SLL;
            else if (funct3 == 2 && !d.word_op) d.alu_op = CORE_ALU_SLT;
            else if (funct3 == 3 && !d.word_op) d.alu_op = CORE_ALU_SLTU;
            else if (funct3 == 4 && !d.word_op) d.alu_op = CORE_ALU_XOR;
            else if (funct3 == 5) d.alu_op = CORE_ALU_SRL;
            else if (funct3 == 6 && !d.word_op) d.alu_op = CORE_ALU_OR;
            else if (funct3 == 7 && !d.word_op) d.alu_op = CORE_ALU_AND;
            else d.legal = 1'b0;
        end else if (funct7 == 7'h20) begin
            if (funct3 == 0) d.alu_op = CORE_ALU_SUB;
            else if (funct3 == 5) d.alu_op = CORE_ALU_SRA;
            else d.legal = 1'b0;
        end else if (funct7 == 7'h01) begin
            d.is_muldiv = 1'b1;
            if (funct3 == 0) d.muldiv_op = CORE_MDU_MUL;
            else if (!d.word_op && funct3 == 1) d.muldiv_op = CORE_MDU_MULH;
            else if (!d.word_op && funct3 == 2) d.muldiv_op = CORE_MDU_MULHSU;
            else if (!d.word_op && funct3 == 3) d.muldiv_op = CORE_MDU_MULHU;
            else if (funct3 == 4) d.muldiv_op = CORE_MDU_DIV;
            else if (funct3 == 5) d.muldiv_op = CORE_MDU_DIVU;
            else if (funct3 == 6) d.muldiv_op = CORE_MDU_REM;
            else if (funct3 == 7) d.muldiv_op = CORE_MDU_REMU;
            else d.legal = 1'b0;
        end else d.legal = 1'b0;
    end else if (opcode == 7'h2f) begin
        f = u32_t'(funct3);
        kind = inst >> 27;
        d.legal = (f == 2 || f == 3) &&
            (kind == 0 || kind == 1 || (kind == 2 && d.rs2 == 0) || kind == 3 ||
             kind == 4 || kind == 8 || kind == 12 || kind == 16 || kind == 20 ||
             kind == 24 || kind == 28);
        d.use_rs1 = 1'b1;
        d.use_rs2 = kind != 2;
        d.writes_rd = 1'b1;
        d.mem_width = f == 2 ? 4 : 8;
    end else if (opcode == 7'h73 && inst != 32'h73 && inst != 32'h00100073) begin
        // Privilege checks CSR access and the exact SYSTEM encoding at retirement.
        d.is_system = 1'b1;
        d.writes_rd = (funct3 & 3) != 0;
        d.use_rs1 = funct3 >= 1 && funct3 <= 3;
    end else if (opcode == 7'h0f && funct3 <= 1) begin
        d.is_fence = 1'b1;
    end else begin
        d.legal = 1'b0;
    end
    if (!d.legal) begin
        d.writes_rd = 1'b0;
        d.writes_frd = 1'b0;
        d.use_rs1 = 1'b0;
        d.use_rs2 = 1'b0;
        d.use_frs1 = 1'b0;
        d.use_frs2 = 1'b0;
        d.use_frs3 = 1'b0;
        d.is_load = 1'b0;
        d.is_store = 1'b0;
        d.is_muldiv = 1'b0;
        d.is_fpu = 1'b0;
        d.is_float_mem = 1'b0;
        d.is_system = 1'b0;
    end
    return d;
endfunction

function automatic logic branch_taken(input u8_t kind, input u64_t a, input u64_t b);
    if (kind == CORE_BR_EQ) return a == b;
    if (kind == CORE_BR_NE) return a != b;
    if (kind == CORE_BR_LT) return s64_t'(a) < s64_t'(b);
    if (kind == CORE_BR_GE) return s64_t'(a) >= s64_t'(b);
    return kind == CORE_BR_LTU ? a < b : a >= b;
endfunction

function automatic u8_t interrupt_code(input CoreCsrs p, input u64_t pins);
    u64_t ready;
    u64_t machine;
    u64_t supervisor;
    u64_t eligible;
    ready = (p.mip | pins) & p.mie;
    machine = p.mode < 3 || p.status[3] ? ready & ~p.mideleg : 0;
    supervisor = p.mode == 0 || (p.mode == 1 && p.status[1]) ? ready & p.mideleg : 0;
    eligible = |machine ? machine : supervisor;
    if (eligible[11]) return 11;
    if (eligible[3]) return 3;
    if (eligible[7]) return 7;
    if (eligible[9]) return 9;
    if (eligible[1]) return 1;
    if (eligible[5]) return 5;
    return 0;
endfunction

function automatic CoreTranslate core_translation(input CoreCsrs p, input logic fetch);
    CoreTranslate req;
    req = '0;
    req.satp = p.satp;
    req.mode = p.mode;
    if (!fetch && p.status[17]) req.mode = {6'b0,p.status[12:11]};
    req.sum = p.status[18];
    req.mxr = p.status[19];
    req.fetch = fetch;
    return req;
endfunction

function automatic u64_t amo_update(input u32_t kind, input u64_t old, input u64_t src, input logic word);
    logic less;
    if (word) src = core_sign_extend_32(src);
    if (kind == 0) return old + src;
    if (kind == 1) return src;
    if (kind == 4) return old ^ src;
    if (kind == 8) return old | src;
    if (kind == 12) return old & src;
    less = kind < 24 ? s64_t'(old) < s64_t'(src) : old < src;
    return less == ((kind & 4) == 0) ? old : src;
endfunction

// Expand RV64C into ordinary decoder input. Keep the original length and
// bits alongside the expanded instruction for link addresses and precise exceptions.
function automatic u32_t encode_i(input u32_t op, input u32_t rd, input u32_t f, input u32_t rs, input u32_t imm);
    return op | rd << 7 | f << 12 | rs << 15 | imm << 20;
endfunction

function automatic u32_t compact_mem(input logic store, input logic fp, input logic word, input u32_t base, input u32_t reg_id, input u32_t off);
    u32_t op;
    u32_t f;
    op = (store ? 32'h23 : 3) | (fp ? 4 : 0);
    f = word ? 2 : 3;
    if (!store) return encode_i(op, reg_id, f, base, off);
    return encode_i(op, off & 31, f, base, reg_id) | (off >> 5) << 25;
endfunction

function automatic u32_t expand_c(input u32_t x);
    u32_t q;
    u32_t f;
    u32_t h;
    u32_t rd;
    u32_t rs;
    u32_t a;
    u32_t b;
    u32_t sh;
    u32_t imm;
    u32_t n;
    logic word;
    u32_t off;
    u32_t mode;
    u32_t op;
    u32_t fun;
    logic fp;
    q = x & 3;
    f = x >> 13;
    h = (x >> 12) & 1;
    rd = (x >> 7) & 31;
    rs = (x >> 2) & 31;
    a = 8 + (rd & 7);
    b = 8 + (rs & 7);
    sh = h << 5 | rs;
    imm = {{26{sh[5]}},sh[5:0]};
    if (q == 0) begin
        if (f == 0) begin
            n = (x >> 7 & 15) << 6 | (x >> 11 & 3) << 4 |
                         (x >> 5 & 1) << 3 | (x >> 6 & 1) << 2;
            return |n ? encode_i(32'h13, b, 0, 2, n) : 0;
        end
        if (f == 4) return 0;
        word = (f & 3) == 2;
        off = (x >> 10 & 7) << 3 | (x >> 5 & 1) << 6 |
                       (x >> 6 & 1) << (word ? 2 : 7);
        return compact_mem(f >= 4, (f & 3) == 1, word, a, b, off);
    end
    if (q == 1) begin
        if (f == 0) return encode_i(32'h13, rd, 0, rd, imm);
        if (f == 1) return |rd ? encode_i(32'h1b, rd, 0, rd, imm) : 0;
        if (f == 2) return encode_i(32'h13, rd, 0, 0, imm);
        if (f == 3) begin
            if (imm == 0) return 0;
            if (rd != 2) return 32'h37 | rd << 7 | imm << 12;
            n = h << 9 | (x >> 3 & 3) << 7 | (x >> 5 & 1) << 6 |
                         (x >> 2 & 1) << 5 | (x >> 6 & 1) << 4;
            return encode_i(32'h13, 2, 0, 2, {{22{n[9]}},n[9:0]});
        end
        if (f == 4) begin
            mode = x >> 10 & 3;
            if (mode < 2) return encode_i(32'h13, a, 5, a, sh | mode << 10);
            if (mode == 2) return encode_i(32'h13, a, 7, a, imm);
            op = x >> 5 & 3;
            if (h[0] && op >= 2) return 0;
            fun = (h[0] || op == 0) ? 0 : (op == 1 ? 4 : op + 4);
            return encode_i(h[0] ? 32'h3b : 32'h33, a, fun, a, b) | (op == 0 ? 1 << 30 : 0);
        end
        if (f == 5) begin
            n = h << 11 | (x >> 8 & 1) << 10 | (x >> 9 & 3) << 8 |
                         (x >> 6 & 1) << 7 | (x >> 7 & 1) << 6 | (x >> 2 & 1) << 5 |
                         (x >> 11 & 1) << 4 | (x >> 3 & 7) << 1;
            return 32'h6f | (n & 32'h7fe) << 20 | (h[0] ? 32'h801ff000 : 0);
        end
        off = h << 8 | (x >> 5 & 3) << 6 | (x >> 2 & 1) << 5 |
                       (x >> 10 & 3) << 3 | (x >> 3 & 3) << 1;
        return 32'h63 | a << 15 | (f & 1) << 12 | (off & 30) << 7 |
               (off & 32'h1e0) << 20 | (h[0] ? 32'he0000080 : 0);
    end
    if (f == 0) return encode_i(32'h13, rd, 1, rd, sh);
    if (f == 4) begin
        if (|rs) return encode_i(32'h33, rd, 0, h[0] ? rd : 0, rs);
        if (|rd) return encode_i(32'h67, h, 0, rd, 0);
        return h[0] ? 32'h00100073 : 0;
    end
    word = (f & 3) == 2;
    fp = (f & 3) == 1;
    if (f < 4) begin
        if (!fp && rd == 0) return 0;
        off = h << 5 | (word ? (rs & 3) << 6 | (rs & 28)
                                     : (rs & 7) << 6 | (rs & 24));
        return compact_mem(1'b0, fp, word, 2, rd, off);
    end
    off = word ? (x >> 7 & 3) << 6 | (x >> 9 & 15) << 2
                        : (x >> 7 & 7) << 6 | (x >> 10 & 7) << 3;
    return compact_mem(1'b1, fp, word, 2, rs, off);
endfunction

function automatic logic core_naturally_aligned(input u64_t addr, input u8_t width);
    return (addr & (u64_t'(width) - 64'd1)) == 64'd0;
endfunction

function automatic u64_t core_load_extend(input u64_t value, input u8_t width, input logic is_unsigned);
    u64_t v;
    if (width == 1) begin
        v = value & 64'hff;
        return is_unsigned ? v : core_sign_extend(v, 8);
    end
    if (width == 2) begin
        v = value & 64'hffff;
        return is_unsigned ? v : core_sign_extend(v, 16);
    end
    if (width == 4) begin
        v = value & 64'hffffffff;
        return is_unsigned ? v : core_sign_extend(v, 32);
    end
    return value;
endfunction

function automatic u64_t core_alu_execute(input CoreDecodedInst d, input u64_t lhs, input u64_t rhs);
    u64_t result;
    u6_t shamt;
    result = 0;
    shamt = {rhs[5] && !d.word_op, rhs[4:0]};
    case (d.alu_op)
        CORE_ALU_ADD:  result = lhs + rhs;
        CORE_ALU_SUB:  result = lhs - rhs;
        CORE_ALU_SLL:  result = lhs << shamt;
        CORE_ALU_SLT:  result = {63'b0,$signed(lhs) < $signed(rhs)};
        CORE_ALU_SLTU: result = {63'b0,lhs < rhs};
        CORE_ALU_XOR:  result = lhs ^ rhs;
        CORE_ALU_SRL:  result = (d.word_op ? {32'b0,lhs[31:0]} : lhs) >> shamt;
        CORE_ALU_SRA:  result = $signed(d.word_op ? core_sign_extend_32(lhs) : lhs) >>> shamt;
        CORE_ALU_OR:   result = lhs | rhs;
        CORE_ALU_AND:  result = lhs & rhs;
        default:       result = 0;
    endcase
    return d.word_op ? core_sign_extend_32(result) : result;
endfunction

function automatic CoreIdExStage core_idex_invalid();
    CoreIdExStage s;
    s = '0;
    s.dec = core_decoded_default(0);
    s.dec.legal = 1'b0;
    return s;
endfunction

function automatic CoreExMemStage core_exmem_invalid();
    CoreExMemStage s;
    s = '0;
    s.mem_width = 8;
    return s;
endfunction

function automatic CoreExMemStage core_execute(input CoreIdExStage id, input u64_t lhs, input u64_t rhs_value, input logic fp_illegal);
    CoreDecodedInst d;
    CoreExMemStage e;
    logic read;
    u64_t rhs;
    d = id.dec;
    e = core_exmem_invalid();
    e.valid = id.valid;
    e.pc = id.pc;
    e.inst = id.raw;
    e.system = d.is_system;
    e.fence_i = d.is_fence && (d.inst >> 12 & 7) == 1;
    e.atomic = core_atomic_op(d);
    e.source = lhs;
    e.writes_rd = d.writes_rd;
    e.writes_frd = d.writes_frd;
    e.rd = d.rd;
    e.is_load = d.is_load;
    e.is_store = d.is_store;
    e.is_float_mem = d.is_float_mem;
    e.mem_width = d.mem_width;
    e.mem_unsigned = d.mem_unsigned;
    e.mem_addr = lhs + d.imm;
    e.store_data = rhs_value;
    // FS=Off makes even a misaligned FP load/store an illegal instruction.
    // Check it after instruction fetch faults and before data address checks.
    if (id.fetch_fault != 0 || !d.legal || fp_illegal) begin
        e.writes_rd = 1'b0;
        e.writes_frd = 1'b0;
        e.error = 1'b1;
        e.error_code = id.fetch_fault != 0 ? id.fetch_fault :
                       d.inst == 32'h00100073 ? TRAP_BREAKPOINT :
                       d.inst == 32'h73 ? TRAP_ECALL : CORE_ERR_ILLEGAL_INSTRUCTION;
        e.error_value = id.fetch_fault != 0 ? id.pc + (id.high_half ? 2 : 0) : {32'b0,id.raw};
        return e;
    end
    if (d.is_lui) e.result = d.imm;
    else if (d.is_auipc) e.result = id.pc + d.imm;
    else if (d.is_jal || d.is_jalr) e.result = id.pc + ((id.raw & 3) == 3 ? 4 : 2);
    else if (d.is_load || d.is_store || e.atomic) begin
        if (!core_naturally_aligned(e.mem_addr, d.mem_width)) begin
            e.writes_rd = 1'b0;
            e.writes_frd = 1'b0;
            e.error = 1'b1;
            read = d.is_load || (e.atomic && (d.inst >> 27) == 2);
            e.error_code = read ? CORE_ERR_LOAD_MISALIGNED : CORE_ERR_STORE_MISALIGNED;
            e.error_value = e.mem_addr;
        end
    end else if (!d.is_branch && !d.is_fence) begin
        rhs = d.use_imm ? d.imm : rhs_value;
        e.result = core_alu_execute(d, lhs, rhs);
    end
    return e;
endfunction

function automatic CoreMemWbStage core_to_memwb(input CoreExMemStage e, input u64_t wb_data);
    CoreMemWbStage w;
    w = '0;
    w.valid = e.valid;
    w.pc = e.pc;
    w.inst = e.inst;
    w.writes_rd = e.writes_rd;
    w.writes_frd = e.writes_frd;
    w.rd = e.rd;
    w.wb_data = wb_data;
    return w;
endfunction

function automatic u64_t core_forward_operand(input u64_t original, input logic used, input u5_t rs, input CoreExMemStage ex, input CoreMemWbStage wb);
    if (!used || rs == 0) return 64'd0;
    if (ex.valid && !ex.error && ex.writes_rd && !ex.is_load && ex.rd != 0 && ex.rd == rs) begin
        return ex.result;
    end
    if (wb.valid && wb.writes_rd && wb.rd != 0 && wb.rd == rs) begin
        return wb.wb_data;
    end
    return original;
endfunction

function automatic u64_t core_forward_foperand(input u64_t original, input logic used, input u5_t rs, input CoreExMemStage ex, input CoreMemWbStage wb);
    if (!used) return 64'd0;
    if (ex.valid && !ex.error && ex.writes_frd && !ex.is_load && ex.rd == rs) begin
        return ex.result;
    end
    if (wb.valid && wb.writes_frd && wb.rd == rs) begin
        return wb.wb_data;
    end
    return original;
endfunction

endpackage
