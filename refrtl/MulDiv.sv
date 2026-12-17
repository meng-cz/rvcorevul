// EX can own only one request. Keep counting across traps to drain an orphan.
// The result is consumed on edge 4 (MUL) or 13 (DIV) after acceptance.
module MulDiv import CoreTypes::*; (
    input logic clk, rst, launch, word_op,
    input u8_t kind,
    input u64_t lhs, rhs,
    output u8_t remaining,
    output u64_t result
);
    logic dividing, negate, rem_op, narrow;
    u64_t divisor, quotient, residue;
    u64_t a, b, next_q, next_r, magnitude, corrected;
    u128_t product;
    logic signed_op, neg_a, neg_b, want_rem;
    always_comb begin
        product = lhs * rhs;
        if (kind != CORE_MDU_MULHU && lhs[63]) product[127:64] -= rhs;
        if (kind == CORE_MDU_MULH && rhs[63]) product[127:64] -= lhs;
        signed_op = kind == CORE_MDU_DIV || kind == CORE_MDU_REM;
        want_rem = kind == CORE_MDU_REM || kind == CORE_MDU_REMU;
        a = word_op ? {{32{signed_op && lhs[31]}},lhs[31:0]} : lhs;
        b = word_op ? {{32{signed_op && rhs[31]}},rhs[31:0]} : rhs;
        neg_a = signed_op && a[63];
        neg_b = signed_op && b[63];
    end
    // Eleven groups of six restoring steps, with four steps in the last group.
    always_comb begin
        next_q = quotient;
        next_r = residue;
        for (int i = 0; i < 6; ++i) begin
            if (remaining != 3 || i < 4) begin
                next_r = {next_r[62:0], next_q[63]};
                next_q = {next_q[62:0],1'b0};
                if (next_r >= divisor) begin
                    next_r -= divisor;
                    next_q[0] = 1;
                end
            end
        end
        magnitude = rem_op ? residue : quotient;
        corrected = negate ? -magnitude : magnitude;
    end
    always_ff @(posedge clk) begin
        if (rst) begin
            remaining <= 0;
            result <= 0;
            dividing <= 0;
        end else if (launch) begin
            dividing <= kind > CORE_MDU_MULHU;
            remaining <= kind <= CORE_MDU_MULHU ? CORE_MUL_LATENCY : CORE_DIV_LATENCY;
            if (kind <= CORE_MDU_MULHU) begin
                if (word_op) result <= {{32{product[31]}},product[31:0]};
                else result <= kind == CORE_MDU_MUL ? product[63:0] : product[127:64];
            end else begin
                narrow <= word_op;
                rem_op <= want_rem;
                negate <= want_rem ? neg_a : b != 0 && (neg_a ^ neg_b);
                quotient <= neg_a ? -a : a;
                residue <= 0;
                divisor <= neg_b ? -b : b;
            end
        end else if (remaining != 0) begin
            remaining <= remaining - 1;
            if (dividing && remaining >= 3) begin
                quotient <= next_q;
                residue <= next_r;
            end
            if (dividing && remaining == 2)
                result <= narrow ? {{32{corrected[31]}},corrected[31:0]} : corrected;
        end
    end
endmodule
