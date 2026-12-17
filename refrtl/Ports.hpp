#pragma once
#include <cstddef>
#include <cstdint>

// Verilator presents a packed struct as little-endian 32-bit limbs.
// Consume the fields from the least significant (last declared) member.
template<size_t Width, size_t Offset, class Port>
inline uint64_t field(const Port &p) {
    static_assert(Width <= 64);
    constexpr size_t i = Offset / 32, shift = Offset % 32;
    uint64_t value = p[i] >> shift;
    if constexpr (shift + Width > 32) value |= uint64_t(p[i+1]) << (32-shift);
    if constexpr (shift + Width > 64) value |= uint64_t(p[i+2]) << (64-shift);
    return value & (UINT64_MAX >> (64-Width));
}

struct CoreStatus {
    uint64_t cycle_count;
    uint64_t instret_count;
    uint64_t next_fetch_pc;
    bool if_id_valid;
    bool id_ex_valid;
    bool ex_mem_valid;
    bool mem_wb_valid;
    bool muldiv_busy;
    uint32_t muldiv_remaining;
    bool fpu_busy;
    uint8_t fflags;
    uint8_t frm;
    bool error_pending;
    uint8_t error_code;
    uint64_t error_pc;
    uint32_t error_inst;
    uint64_t error_value;
};
inline CoreStatus read_status(const auto &port) {
    CoreStatus s;
    s.error_value = field<64, 0>(port);
    s.error_inst = field<32, 64>(port);
    s.error_pc = field<64, 96>(port);
    s.error_code = field<8, 160>(port);
    s.error_pending = field<1, 168>(port);
    s.frm = field<8, 169>(port);
    s.fflags = field<8, 177>(port);
    s.fpu_busy = field<1, 185>(port);
    s.muldiv_remaining = field<32, 186>(port);
    s.muldiv_busy = field<1, 218>(port);
    s.mem_wb_valid = field<1, 219>(port);
    s.ex_mem_valid = field<1, 220>(port);
    s.id_ex_valid = field<1, 221>(port);
    s.if_id_valid = field<1, 222>(port);
    s.next_fetch_pc = field<64, 223>(port);
    s.instret_count = field<64, 287>(port);
    s.cycle_count = field<64, 351>(port);
    return s;
}

struct CoreCsrs {
    uint64_t hartid;
    uint8_t mode;
    uint64_t status;
    uint64_t satp;
    uint64_t medeleg;
    uint64_t mideleg;
    uint64_t mie;
    uint64_t mip;
    uint64_t mtvec;
    uint64_t stvec;
    uint64_t mscratch;
    uint64_t sscratch;
    uint64_t mepc;
    uint64_t sepc;
    uint64_t mcause;
    uint64_t scause;
    uint64_t mtval;
    uint64_t stval;
    uint8_t mcounteren;
    uint8_t scounteren;
    bool mfiom;
    bool sfiom;
};
inline CoreCsrs read_csrs(const auto &port) {
    CoreCsrs s;
    s.sfiom = field<1, 0>(port);
    s.mfiom = field<1, 1>(port);
    s.scounteren = field<8, 2>(port);
    s.mcounteren = field<8, 10>(port);
    s.stval = field<64, 18>(port);
    s.mtval = field<64, 82>(port);
    s.scause = field<64, 146>(port);
    s.mcause = field<64, 210>(port);
    s.sepc = field<64, 274>(port);
    s.mepc = field<64, 338>(port);
    s.sscratch = field<64, 402>(port);
    s.mscratch = field<64, 466>(port);
    s.stvec = field<64, 530>(port);
    s.mtvec = field<64, 594>(port);
    s.mip = field<64, 658>(port);
    s.mie = field<64, 722>(port);
    s.mideleg = field<64, 786>(port);
    s.medeleg = field<64, 850>(port);
    s.satp = field<64, 914>(port);
    s.status = field<64, 978>(port);
    s.mode = field<8, 1042>(port);
    s.hartid = field<64, 1050>(port);
    return s;
}

struct BranchPredictorStats {
    uint64_t prediction_count;
    uint64_t misprediction_count;
    uint64_t btb_hit_count;
};
inline BranchPredictorStats read_stats(const auto &port) {
    BranchPredictorStats s;
    s.btb_hit_count = field<64, 0>(port);
    s.misprediction_count = field<64, 64>(port);
    s.prediction_count = field<64, 128>(port);
    return s;
}

struct CoreMemWbStage {
    bool valid;
    uint64_t pc;
    uint32_t inst;
    bool writes_rd;
    bool writes_frd;
    uint8_t rd;
    uint64_t wb_data;
};
inline CoreMemWbStage read_commit(const auto &port) {
    CoreMemWbStage s;
    s.wb_data = field<64, 0>(port);
    s.rd = field<5, 64>(port);
    s.writes_frd = field<1, 69>(port);
    s.writes_rd = field<1, 70>(port);
    s.inst = field<32, 71>(port);
    s.pc = field<64, 103>(port);
    s.valid = field<1, 167>(port);
    return s;
}
