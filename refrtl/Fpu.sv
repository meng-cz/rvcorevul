// Single outstanding operation. EX always consumes RESPONSE, including
// responses whose instruction was interrupted. FMA rounds only once.
module Fpu import CoreTypes::*; import FpOps::*; (
    input logic clk, rst, start,
    input u32_t inst,
    input u64_t rs1, rs2, rs3,
    input u3_t frm,
    output logic busy, ready,
    output FpuResult result
);
    typedef enum logic [5:0] {
        IDLE, COMPUTE, ARITH, PRODUCT, PRODUCT_DONE, FMA_PREP,
        SCALE, ALIGN_A, ALIGN_B, COMPARE, SUM,
        DIV_PREP, DIV_START, ITERATE, DIV_FINISH,
        CONVERT, INT_SHIFT, INT_GS, INT_ROUND, INT_CARRY, INT_LIMIT,
        PACK_IN, PACK_LOD, PACK_EXP, PACK_SCALE, PACK_PREP,
        PACK_SHIFT, PACK_GS, PACK_ROUND, PACK_CARRY, PACK_RENORM, PACK_OUT, RESPONSE
    } State;
    State state;
    FpuUnpacked a, b, c;
    u32_t insn;
    u64_t raw;
    logic dbl, fused;
    u8_t rm, step;
    wire [4:0] op = insn[31:27];
    wire mul = !fused && op == 2;
    wire root = op == 11;
    wire word_op = !insn[21];
    wire unsigned_op = insn[20];
    wire signed [31:0] frac = dbl ? 52 : 23;
    wire signed [31:0] emin = dbl ? -1022 : -126;
    wire signed [31:0] emax = dbl ? 1023 : 127;
    FpuArithResult computed;

    // Arithmetic alignment and segmented magnitude accumulation.
    logic [105:0] product;
    u256_t mag_a, mag_b, left, right, accum;
    logic sign_a, sign_b, sum_sign, subtract, carry;
    s32_t scale_a, scale_b, common_scale;
    // The radix-two recurrence generates 64 fraction bits, with one jam bit.
    logic [129:0] residue;
    u128_t radicand, quotient;
    u64_t divisor;
    s32_t div_scale;
    // Conversion and common packer.
    logic [64:0] int_mag;
    u256_t mag;
    u64_t rounded;
    s32_t exponent, shift;
    u8_t leading;
    logic guard_bit, sticky, next_bit, inexact;
    assign busy = state != IDLE;
    assign ready = state == RESPONSE;

    always_ff @(posedge clk) begin
        if (rst) begin
            state <= IDLE;
            result <= '0;
        end else case (state)
            IDLE: if (start) begin
                logic is_fused, fmt;
                is_fused = inst[6:0] != 7'h53;
                fmt = inst[25];
                a <= fpu_unpack(rs1, !is_fused && inst[31:27] == 8 ? !fmt : fmt);
                b <= fpu_unpack(rs2, fmt);
                c <= fpu_unpack(rs3, fmt);
                insn <= inst;
                raw <= rs1;
                fused <= is_fused;
                dbl <= fmt;
                rm <= fpu_effective_rm(u8_t'(inst[14:12]), u8_t'(frm));
                state <= COMPUTE;
            end
            COMPUTE: begin
                if (fused || op <= 2) begin
                    if (!fused && op == 1) begin
                        b.sign <= !b.sign;
                        if (dbl) b.raw[63] <= !b.raw[63];
                        else b.raw[31] <= !b.raw[31];
                    end
                    state <= ARITH;
                end else if (op == 3 || root) state <= DIV_PREP;
                else if (op == 8 || op == 24 || op == 26) state <= CONVERT;
                else begin
                    computed <= fpu_misc_calc(a, b, u8_t'(op), u8_t'(insn[14:12]), raw, dbl);
                    state <= PACK_IN;
                end
            end
            ARITH: begin
                FpuArithResult special;
                special = arith_special(a, b, c, mul, fused, dbl, insn[3], insn[2], rm);
                if (special.direct) begin
                    computed <= special;
                    state <= PACK_IN;
                end else if (mul || fused) begin
                    product <= a.significand[52:0] * b.significand[52:0];
                    scale_a <= a.exponent + b.exponent - 2*frac;
                    sign_a <= a.sign ^ b.sign ^ (fused && insn[3]);
                    step <= 4;
                    state <= PRODUCT;
                end else begin
                    mag_a <= {64'b0, a.significand, 128'b0};
                    mag_b <= {64'b0, b.significand, 128'b0};
                    scale_a <= a.exponent - frac;
                    scale_b <= b.exponent - frac;
                    sign_a <= a.sign;
                    sign_b <= b.sign;
                    state <= SCALE;
                end
            end
            PRODUCT: begin
                step <= step - 1;
                if (step == 1) state <= PRODUCT_DONE;
            end
            PRODUCT_DONE: begin
                if (fused) begin
                    mag_a <= {22'b0, product, 128'b0};
                    mag_b <= {64'b0, c.significand, 128'b0};
                    sign_b <= c.sign ^ insn[2];
                    scale_b <= c.exponent - frac;
                    state <= FMA_PREP;
                end else begin
                    computed <= finite_value(sign_a, u256_t'(product), scale_a);
                    state <= PACK_IN;
                end
            end
            FMA_PREP: begin
                if (a.zero || b.zero) scale_a <= scale_b;
                else if (c.zero) scale_b <= scale_a;
                state <= SCALE;
            end
            SCALE: begin
                common_scale <= scale_a > scale_b ? scale_a : scale_b;
                step <= fused ? 1 : 0;
                state <= ALIGN_A;
            end
            ALIGN_A: begin
                if (step != 0) step <= 0;
                else begin
                    mag_a <= align_right(mag_a, common_scale - scale_a);
                    state <= ALIGN_B;
                end
            end
            ALIGN_B: begin
                mag_b <= align_right(mag_b, common_scale - scale_b);
                state <= COMPARE;
            end
            COMPARE: begin
                left <= mag_a >= mag_b ? mag_a : mag_b;
                right <= mag_a >= mag_b ? mag_b : mag_a;
                sum_sign <= mag_a >= mag_b ? sign_a : sign_b;
                subtract <= sign_a ^ sign_b;
                carry <= sign_a ^ sign_b;
                step <= 0;
                state <= SUM;
            end
            SUM: begin
                logic [64:0] limb;
                limb = {1'b0,left[63:0]} + {1'b0,right[63:0] ^ {64{subtract}}} + {64'b0,carry};
                if (step < 4) begin
                    accum <= {limb[63:0], accum[255:64]};
                    left <= left >> 64;
                    right <= right >> 64;
                    carry <= limb[64];
                end
                if (step == 4 && subtract && accum == 0) sum_sign <= rm == FP_RM_RDN;
                if (step == 5) begin
                    computed <= finite_value(sum_sign, accum, common_scale - 128);
                    state <= PACK_IN;
                end
                step <= step + 1;
            end
            DIV_PREP: begin
                computed <= div_special(a, b, root, dbl);
                state <= DIV_START;
            end
            DIV_START: begin
                u8_t sa, sb;
                u64_t na, nb;
                s32_t adjusted;
                if (computed.direct) state <= PACK_IN;
                else begin
                    sa = 52 - msb(u256_t'(a.significand));
                    sb = 52 - msb(u256_t'(b.significand));
                    na = a.significand << sa;
                    nb = b.significand << sb;
                    adjusted = a.exponent - (root ? frac : b.exponent) - s32_t'(sa);
                    if (root) begin
                        radicand <= {na,64'b0} << adjusted[0];
                        div_scale <= (adjusted >>> 1) - 32;
                        residue <= 0;
                        quotient <= 0;
                    end else begin
                        divisor <= nb;
                        residue <= {66'b0,na >= nb ? na - nb : na};
                        quotient <= {127'b0,na >= nb};
                        div_scale <= adjusted + s32_t'(sb) - 64;
                    end
                    step <= 0;
                    state <= ITERATE;
                end
            end
            ITERATE: begin
                logic [129:0] shifted, trial;
                shifted = root ? {residue[127:0],radicand[127:126]} : residue << 1;
                trial = root ? {quotient,2'b01} : {66'b0,divisor};
                residue <= shifted >= trial ? shifted - trial : shifted;
                quotient <= {quotient[126:0],shifted >= trial};
                if (root) radicand <= radicand << 2;
                step <= step + 1;
                if (step == 63) state <= DIV_FINISH;
            end
            DIV_FINISH: begin
                computed <= finite_value(!root && (a.sign ^ b.sign), {128'b0,quotient[127:1],quotient[0] | (|residue)}, div_scale);
                state <= PACK_IN;
            end
            CONVERT: begin
                state <= PACK_IN;
                if (op == 8) begin
                    if (a.nan) computed <= direct(fpu_canonical_nan(dbl), a.snan ? FP_FFLAG_NV : 0);
                    else if (a.inf) computed <= direct(fpu_infinity(a.sign, dbl), 0);
                    else if (a.zero) computed <= direct(fpu_zero(a.sign, dbl), 0);
                    else computed <= finite_value(a.sign, u256_t'(a.significand), a.exponent - (dbl ? 23 : 52));
                end else if (op == 26) begin
                    logic negative;
                    u64_t absolute;
                    negative = !unsigned_op && (word_op ? raw[31] : raw[63]);
                    absolute = negative ? -raw : raw;
                    if (word_op) absolute[63:32] = 0;
                    computed <= finite_value(negative, u256_t'(absolute), 0);
                end else begin
                    shift <= frac - a.exponent;
                    mag <= u256_t'(a.significand);
                    state <= INT_SHIFT;
                end
            end
            INT_SHIFT: begin
                int_mag <= shift < 0 ? mag[64:0] << -shift : mag[64:0] >> shift;
                state <= INT_GS;
            end
            INT_GS: begin
                guard_bit <= shift > 0 && shift <= 256 && mag[shift-1];
                sticky <= shift > 1 && |(mag & ~('1 << (shift-1)));
                state <= INT_ROUND;
            end
            INT_ROUND: begin
                inexact <= guard_bit || sticky;
                carry <= increment(rm, a.sign, int_mag[0], guard_bit, sticky);
                state <= INT_CARRY;
            end
            INT_CARRY: begin
                int_mag <= int_mag + {64'b0,carry};
                state <= INT_LIMIT;
            end
            INT_LIMIT: begin
                computed <= int_result(a, word_op, unsigned_op, inexact, int_mag);
                state <= PACK_IN;
            end
            // The 18-cycle packer is shared by all operations, even moves
            // and special results. Jam discarded bits before rounding.
            PACK_IN: begin
                mag <= computed.magnitude;
                state <= PACK_LOD;
            end
            PACK_LOD: begin
                leading <= msb(mag);
                state <= PACK_EXP;
            end
            PACK_EXP: begin
                exponent <= computed.scale + s32_t'(leading);
                state <= PACK_SCALE;
            end
            PACK_SCALE: begin
                shift <= (exponent < emin ? emin : exponent) - frac - computed.scale;
                state <= PACK_PREP;
            end
            PACK_PREP: begin
                guard_bit <= shift > 0 && shift <= 256 && mag[shift-1];
                next_bit <= shift >= 2 && shift <= 256 && mag[shift-2];
                sticky <= shift > 1 && |(mag & ~('1 << (shift-1)));
                if (shift >= 256) mag <= 0;
                step <= 0;
                state <= PACK_SHIFT;
            end
            PACK_SHIFT: begin
                u32_t distance;
                distance = shift < 0 ? -shift : shift;
                if (distance[step[4:0]]) mag <= shift < 0 ? mag << (1 << step) : mag >> (1 << step);
                step <= step + 1;
                if (step == 7) state <= PACK_GS;
            end
            PACK_GS: begin
                rounded <= mag[63:0];
                inexact <= guard_bit || sticky;
                state <= PACK_ROUND;
            end
            PACK_ROUND: begin
                {carry,rounded[31:0]} <= {1'b0,rounded[31:0]} +
                    {32'b0,increment(rm, computed.sign, rounded[0], guard_bit, sticky)};
                state <= PACK_CARRY;
            end
            PACK_CARRY: begin
                if (carry) rounded[63:32] <= rounded[63:32] + 1;
                state <= PACK_RENORM;
            end
            PACK_RENORM: begin
                if (rounded[frac+1]) begin
                    rounded <= rounded >> 1;
                    exponent <= exponent + 1;
                end
                state <= PACK_OUT;
            end
            PACK_OUT: begin
                logic normal, tiny, nearest, to_inf;
                u32_t biased;
                normal = rounded[frac];
                nearest = rm == FP_RM_RNE || rm == FP_RM_RMM;
                tiny = !normal || (exponent < emin && !(guard_bit && (nearest ? next_bit : sticky)));
                to_inf = nearest || (rm == FP_RM_RUP && !computed.sign) ||
                                    (rm == FP_RM_RDN && computed.sign);
                biased = normal ? (exponent < emin ? emin : exponent) + emax : 0;
                if (computed.direct) result <= '{computed.value,computed.flags};
                else if (exponent > emax && |computed.magnitude) begin
                    result.flags <= FP_FFLAG_OF | FP_FFLAG_NX;
                    if (to_inf) result.value <= fpu_infinity(computed.sign, dbl);
                    else result.value <= dbl ? {computed.sign,63'h7fefffffffffffff} :
                                               {32'hffffffff,computed.sign,31'h7f7fffff};
                end else begin
                    result.flags <= {6'b0,tiny && inexact,inexact};
                    result.value <= dbl ? {computed.sign,biased[10:0],rounded[51:0]} :
                                          {32'hffffffff,computed.sign,biased[7:0],rounded[22:0]};
                end
                state <= RESPONSE;
            end
            RESPONSE: state <= IDLE;
            default: state <= IDLE;
        endcase
    end
endmodule
