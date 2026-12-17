package FpOps;
import CoreTypes::*;

function automatic u8_t fpu_effective_rm(input u8_t rm, input u8_t frm);
    u8_t selected;
    selected = (rm == FP_RM_DYN) ? frm : rm;
    return (selected <= FP_RM_RMM) ? selected : u8_t'(FP_RM_RNE);
endfunction

function automatic u64_t fpu_box(input u64_t raw, input logic is_double);
    return is_double ? raw : (raw | 64'hffffffff00000000);
endfunction

function automatic u64_t fpu_canonical_nan(input logic is_double);
    return is_double ? 64'h7ff8000000000000 : 64'hffffffff7fc00000;
endfunction

function automatic u64_t fpu_infinity(input logic sign, input logic is_double);
    if (is_double) return (sign ? 64'h8000000000000000 : 64'd0) | 64'h7ff0000000000000;
    return 64'hffffffff00000000 | (sign ? 64'h80000000 : 64'd0) | 64'h7f800000;
endfunction

function automatic u64_t fpu_zero(input logic sign, input logic is_double);
    if (is_double) return sign ? 64'h8000000000000000 : 64'd0;
    return 64'hffffffff00000000 | (sign ? 64'h80000000 : 64'd0);
endfunction

function automatic FpuResult fpu_make_result(input u64_t value, input u8_t flags);
    FpuResult out;
    out.value = value;
    out.flags = flags;
    return out;
endfunction

function automatic FpuUnpacked fpu_unpack(input u64_t boxed, input logic is_double);
    FpuUnpacked value;
    logic bad_box;
    u64_t raw;
    u32_t exp_field;
    u64_t fraction;
    u32_t raw32;
    value = '0;
    bad_box = !is_double && ((boxed >> 32) != 64'hffffffff);
    raw = is_double ? boxed : (boxed & 64'hffffffff);
    if (bad_box) raw = 64'h7fc00000;
    value.raw = raw;
    value.sign = is_double ? ((raw >> 63) != 64'd0) : (((raw >> 31) & 64'd1) != 64'd0);
    if (is_double) begin
        exp_field = u32_t'((raw >> 52) & 64'h7ff);
        fraction = raw & 64'h000fffffffffffff;
        value.zero = exp_field == 0 && fraction == 64'd0;
        value.subnormal = exp_field == 0 && fraction != 64'd0;
        value.inf = exp_field == 32'h7ff && fraction == 64'd0;
        value.nan = exp_field == 32'h7ff && fraction != 64'd0;
        value.snan = value.nan && ((fraction & 64'h0008000000000000) == 64'd0);
        value.exponent = (exp_field == 0) ? -1022 : s32_t'(exp_field) - 1023;
        value.significand = (exp_field == 0) ? fraction : (fraction | 64'h0010000000000000);
    end else begin
        raw32 = u32_t'(raw);
        exp_field = (raw32 >> 23) & 32'hff;
        fraction = {41'b0,raw32[22:0]};
        value.zero = exp_field == 0 && fraction == 0;
        value.subnormal = exp_field == 0 && fraction != 0;
        value.inf = exp_field == 32'hff && fraction == 0;
        value.nan = exp_field == 32'hff && fraction != 0;
        value.snan = value.nan && !fraction[22];
        value.exponent = (exp_field == 0) ? -126 : s32_t'(exp_field) - 127;
        value.significand = (exp_field == 0) ? fraction : (fraction | 64'h00800000);
    end
    return value;
endfunction

function automatic u16_t fpu_classify(input FpuUnpacked a);
    if (a.inf) return u16_t'(1 << (a.sign ? 0 : 7));
    if (a.nan) return u16_t'(1 << (a.snan ? 8 : 9));
    if (a.zero) return u16_t'(1 << (a.sign ? 3 : 4));
    if (a.subnormal) return u16_t'(1 << (a.sign ? 2 : 5));
    return u16_t'(1 << (a.sign ? 1 : 6));
endfunction

function automatic logic fpu_less(input FpuUnpacked a, input FpuUnpacked b, input logic is_double);
    u64_t mask;
    u64_t raw_a;
    u64_t raw_b;
    if (a.zero && b.zero) return 1'b0;
    if (a.sign != b.sign) return a.sign;
    mask = is_double ? 64'h7fffffffffffffff : 64'h7fffffff;
    raw_a = a.raw & mask;
    raw_b = b.raw & mask;
    return a.sign ? (raw_a > raw_b) : (raw_a < raw_b);
endfunction

function automatic FpuResult fpu_compare(input FpuUnpacked a, input FpuUnpacked b, input u8_t funct3, input logic is_double);
    logic quiet_compare;
    logic equal;
    logic less;
    logic value;
    quiet_compare = funct3 == 2;
    if (a.nan || b.nan) return fpu_make_result(0,
        (!quiet_compare || a.snan || b.snan) ? u8_t'(FP_FFLAG_NV) : 0);
    equal = (a.zero && b.zero) || a.raw == b.raw;
    less = fpu_less(a, b, is_double);
    value = (funct3 == 2) ? equal : ((funct3 == 1) ? less : (less || equal));
    return fpu_make_result(value ? 64'd1 : 64'd0, 0);
endfunction

function automatic FpuResult fpu_minmax(input FpuUnpacked a, input FpuUnpacked b, input logic is_max, input logic is_double);
    u8_t flags;
    logic choose_a;
    flags = (a.snan || b.snan) ? u8_t'(FP_FFLAG_NV) : 0;
    if (a.nan && b.nan) return fpu_make_result(fpu_canonical_nan(is_double), flags);
    if (a.nan) return fpu_make_result(fpu_box(b.raw, is_double), flags);
    if (b.nan) return fpu_make_result(fpu_box(a.raw, is_double), flags);
    if (a.zero && b.zero) return fpu_make_result(fpu_zero(is_max ? (a.sign && b.sign) : (a.sign || b.sign), is_double), flags);
    choose_a = is_max ? fpu_less(b, a, is_double) : fpu_less(a, b, is_double);
    return fpu_make_result(fpu_box(choose_a ? a.raw : b.raw, is_double), flags);
endfunction

// Non-arithmetic, non-convert remainder (fsgnj/fminmax/compare/classify/move).
function automatic FpuArithResult fpu_misc_calc(input FpuUnpacked a, input FpuUnpacked b, input u8_t op, input u8_t funct3, input u64_t rs1, input logic is_double);
    FpuArithResult r;
    u64_t sign_mask;
    u64_t chosen_sign;
    u64_t value;
    FpuResult m;
    FpuResult c;
    r = '0;
    r.direct = 1'b1;
    sign_mask = is_double ? 64'h8000000000000000 : 64'h0000000080000000;
    if (op == 4) begin
        chosen_sign = (funct3 == 0) ? (b.sign ? sign_mask : 64'd0) :
                               ((funct3 == 1) ? ((b.raw & sign_mask) ^ sign_mask) :
                                                 ((a.raw ^ b.raw) & sign_mask));
        value = (a.raw & ~sign_mask) | chosen_sign;
        if (!is_double) value |= 64'hffffffff00000000;
        r.value = value;
        r.flags = 0;
        return r;
    end
    if (op == 5) begin
        m = fpu_minmax(a, b, funct3 == 1, is_double);
        r.value = m.value;
        r.flags = m.flags;
        return r;
    end
    if (op == 8'h14) begin
        c = fpu_compare(a, b, funct3, is_double);
        r.value = c.value;
        r.flags = c.flags;
        return r;
    end
    if (op == 8'h1c) begin
        r.value = (funct3 == 1) ? u64_t'(fpu_classify(a))
                                 : (is_double ? rs1
                                              : (((rs1 & 64'h80000000) != 64'd0)
                                                     ? (rs1 | 64'hffffffff00000000)
                                                     : (rs1 & 64'hffffffff)));
        r.flags = 0;
        return r;
    end
    if (op == 8'h1e) begin
        r.value = is_double ? rs1 : (64'hffffffff00000000 | (rs1 & 64'hffffffff));
        r.flags = 0;
        return r;
    end
    // Any other operation is illegal; the reference misc_calc leaves its
    // canonical-NaN / NV defaults in that case.
    r.value = fpu_canonical_nan(is_double);
    r.flags = u8_t'(FP_FFLAG_NV);
    return r;
endfunction

// Values sent to the shared packer are either final bits or an unsigned
// magnitude times a signed power of two. Never use host floating point.
function automatic FpuArithResult direct(input u64_t value, input u8_t flags);
    return '{direct:1'b1, value:value, flags:flags, default:'0};
endfunction

function automatic FpuArithResult finite_value(input logic sign, input u256_t mag, input s32_t scale);
    return '{sign:sign, magnitude:mag, scale:scale, default:'0};
endfunction

function automatic u8_t msb(input u256_t mag);
    u8_t pos;
    pos = 0;
    for (int i = 0; i < 256; i++) if (mag[i]) pos = i[7:0];
    return pos;
endfunction

function automatic u256_t align_right(input u256_t mag, input u32_t amount);
    u256_t shifted;
    shifted = mag >> amount;
    shifted[0] |= |(mag & ~('1 << amount));
    return shifted;
endfunction

function automatic logic increment(input u8_t rm, input logic sign, lsb, guard, sticky);
    case (rm)
        FP_RM_RNE: return guard && (sticky || lsb);
        FP_RM_RDN: return sign && (guard || sticky);
        FP_RM_RUP: return !sign && (guard || sticky);
        FP_RM_RMM: return guard;
        default: return 0;
    endcase
endfunction

function automatic FpuArithResult arith_special(
    input FpuUnpacked a, b, c, input logic mul, fused, dbl, neg_p, neg_c,
    input u8_t rm);
    logic ps, cs, invalid, opposite, invalid_product;
    ps = a.sign ^ b.sign ^ neg_p;
    cs = c.sign ^ neg_c;
    opposite = a.sign != b.sign;
    invalid_product = (mul || fused) && ((a.inf && b.zero) || (a.zero && b.inf));
    invalid = a.snan || b.snan || (fused && c.snan) || invalid_product;
    if (invalid || a.nan || b.nan || (fused && c.nan))
        return direct(fpu_canonical_nan(dbl), invalid ? FP_FFLAG_NV : 0);
    if (mul || fused) begin
        if (a.inf || b.inf) begin
            if (fused && c.inf && ps != cs) return direct(fpu_canonical_nan(dbl), FP_FFLAG_NV);
            return direct(fpu_infinity(ps, dbl), 0);
        end
        if (fused && c.inf) return direct(fpu_infinity(cs, dbl), 0);
        if (!fused && (a.zero || b.zero)) return direct(fpu_zero(ps, dbl), 0);
    end else begin
        if (a.inf && b.inf && opposite) return direct(fpu_canonical_nan(dbl), FP_FFLAG_NV);
        if (a.inf) return direct(fpu_infinity(a.sign, dbl), 0);
        if (b.inf) return direct(fpu_infinity(b.sign, dbl), 0);
        if (a.zero && b.zero) return direct(fpu_zero(opposite ? rm == FP_RM_RDN : a.sign, dbl), 0);
        if (a.zero) return direct(fpu_box(b.raw, dbl), 0);
        if (b.zero) return direct(fpu_box(a.raw, dbl), 0);
    end
    return '0;
endfunction

function automatic FpuArithResult div_special(input FpuUnpacked a, b, input logic root, dbl);
    logic sign;
    sign = a.sign ^ b.sign;
    if (a.nan || (!root && b.nan))
        return direct(fpu_canonical_nan(dbl), a.snan || (!root && b.snan) ? FP_FFLAG_NV : 0);
    if (root) begin
        if (a.sign && !a.zero) return direct(fpu_canonical_nan(dbl), FP_FFLAG_NV);
        if (a.inf || a.zero) return direct(fpu_box(a.raw, dbl), 0);
    end else begin
        if ((a.inf && b.inf) || (a.zero && b.zero)) return direct(fpu_canonical_nan(dbl), FP_FFLAG_NV);
        if (a.inf) return direct(fpu_infinity(sign, dbl), 0);
        if (b.inf || a.zero) return direct(fpu_zero(sign, dbl), 0);
        if (b.zero) return direct(fpu_infinity(sign, dbl), FP_FFLAG_DZ);
    end
    return '0;
endfunction

function automatic FpuArithResult int_result(
    input FpuUnpacked a, input logic word_op, unsigned_op, inexact,
    input logic [64:0] mag);
    logic [64:0] limit;
    logic invalid;
    u64_t bits;
    limit = 65'd1 << ((word_op ? 32 : 64) - (unsigned_op ? 0 : 1));
    invalid = a.nan || a.inf || $signed(a.exponent) >= (word_op ? 32 : 64) ||
              (unsigned_op && a.sign && |mag) ||
              (a.sign && !unsigned_op ? mag > limit : mag >= limit);
    if (invalid) begin
        if (a.sign && !a.nan) bits = unsigned_op ? 0 : limit[63:0];
        else bits = limit[63:0] - 1;
    end else bits = a.sign ? -mag[63:0] : mag[63:0];
    if (word_op) bits[63:32] = {32{bits[31]}};
    return direct(bits, invalid ? FP_FFLAG_NV : inexact ? FP_FFLAG_NX : 0);
endfunction
endpackage
