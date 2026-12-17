#pragma once
#include <algorithm>
#include <array>
#include <bit>
#include <chrono>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <utility>

// Both paths transfer eight little-endian lanes per line. No pointer to
// simulator storage is kept after a callback or a Verilator evaluation.
using Line = std::array<uint64_t,8>;
static_assert(std::endian::native == std::endian::little);

class CacheBus {
    std::array<uint64_t,16384> ram{};
    uint64_t device_word = 0;
    unsigned devices = 0;
    bool writing = false;
    uint64_t write_base = 0;
    Line staged{};
    struct Events {
        uint64_t read, write, device, data, width, store, result;
        Line filled, updated;
    } events{};
    std::ifstream expected;
    std::ofstream recorded;
    const char *final = std::getenv("REF_FINAL");

protected:
    bool tracing = false;
    unsigned cycles = 0;

    void open_trace() {
        if (const char *path = std::getenv("REF_RECORD")) recorded.open(path, std::ios::binary);
        if (const char *path = std::getenv("REF_CHECK")) expected.open(path, std::ios::binary);
        tracing = recorded.is_open() || expected.is_open();
        if (!recorded || !expected || (tracing && final) ||
            (recorded.is_open() && expected.is_open())) std::exit(2);
    }
    void close_trace() {
        if (expected.is_open() && expected.peek() != EOF) {
            std::fprintf(stderr, "Reference continues after cycle %u\n", cycles);
            std::exit(1);
        }
        if (recorded.is_open() && !recorded.flush()) std::exit(2);
        if (expected.is_open()) std::fprintf(stderr, "MATCH %u cycles\n", cycles);
    }
    template<class Words>
    void block(const char *label, const Words &words, int hart = -1) {
        static_assert(sizeof(words[0]) == 8);
        auto n = std::size(words);
        if (recorded.is_open()) {
            if (!recorded.write(reinterpret_cast<const char *>(std::data(words)), n*8)) std::exit(2);
        } else if (expected.is_open()) {
            uint64_t ref[64];
            if (n > 64 || !expected.read(reinterpret_cast<char *>(ref), n*8)) {
                std::fprintf(stderr, "Short reference at cycle %u\n", cycles);
                std::exit(1);
            }
            for (size_t i = 0; i < n; ++i) if (words[i] != ref[i]) {
                std::fprintf(stderr, "Cycle %u hart %d %s[%zu] sim=%llx sv=%llx\n",
                             cycles, hart, label, i, (unsigned long long)ref[i],
                             (unsigned long long)words[i]);
                std::exit(1);
            }
        }
    }
    void load() {
        const char *path = std::getenv("CLUSTER_IMAGE");
        if (!path || !std::ifstream(path, std::ios::binary).read(
                reinterpret_cast<char *>(ram.data()), sizeof(ram))) std::exit(2);
    }
    void dump() {
        const char *path = std::getenv("CLUSTER_DUMP");
        if (!path || !std::ofstream(path, std::ios::binary).write(
                reinterpret_cast<const char *>(ram.data()), sizeof(ram))) std::exit(2);
    }
    uint64_t word(uint64_t addr) const {
        if (addr >= sizeof(ram) || (addr & 7)) std::abort();
        return ram[addr/8];
    }
    void edge() {
        ++cycles;
        if (writing) {
            std::copy(staged.begin(), staged.end(), ram.begin()+write_base/8);
            writing = false;
        }
    }
    void cache_state(const auto &s, bool last) {
        if (last && final) {
            recorded.open(final, std::ios::binary);
            if (!recorded) std::exit(2);
        }
        const uint64_t fields[] = {s.i_fills, s.d_hits, s.d_misses, s.invalidations,
            s.l2_hits, s.l2_misses, s.replacements, s.writes, s.sc_success, s.sc_fail,
            s.amo, s.contention, device_word, devices, cycles};
        block("cache", fields);
        if (tracing) {
            const uint64_t requests[] = {events.read, events.write, events.device, events.data,
                                         events.width, events.store, events.result};
            block("backing", requests);
            if (events.read) block("refill", events.filled);
            if (events.write) block("publish", events.updated);
            events = {};
        }
    }
    void report(const auto &s) const {
        std::printf("cycles=%u io=%u I=%llu D=%llu miss=%llu L2=%llu ram=%llu evict=%llu "
                    "inv=%llu writes=%llu amo=%llu sc=%llu fail=%llu contended=%llu\n",
                    cycles, devices, (unsigned long long)s.i_fills, (unsigned long long)s.d_hits,
                    (unsigned long long)s.d_misses, (unsigned long long)s.l2_hits,
                    (unsigned long long)s.l2_misses, (unsigned long long)s.replacements,
                    (unsigned long long)s.invalidations, (unsigned long long)s.writes,
                    (unsigned long long)s.amo, (unsigned long long)s.sc_success,
                    (unsigned long long)s.sc_fail, (unsigned long long)s.contention);
    }
public:
    Line read(uint64_t base) {
        if ((base & 63) || base >= sizeof(ram)) std::abort();
        Line line;
        std::copy_n(ram.begin()+base/8, 8, line.begin());
        if (tracing) {
            events.read = base + 1;
            events.filled = line;
        }
        return line;
    }
    void write(uint64_t base, const Line &line) {
        if ((base & 63) || base >= sizeof(ram) || writing) std::abort();
        writing = true;
        write_base = base;
        staged = line;
        if (tracing) {
            events.write = base + 1;
            events.updated = line;
        }
    }
    uint64_t device(const auto &op) {
        if (op.atomic || (op.addr & ~7ULL) != 0x10000000 || !op.width || op.width > 8) std::abort();
        unsigned shift = (op.addr & 7)*8;
        uint64_t mask = (~0ULL >> (64 - 8*op.width)) << shift;
        uint64_t old = (device_word & mask) >> shift;
        if (op.store) device_word = (device_word & ~mask) | ((op.data << shift) & mask);
        ++devices;
        if (tracing) {
            events.device = op.addr;
            events.data = op.data;
            events.width = op.width;
            events.store = op.store;
            events.result = old;
        }
        return old;
    }
};

template<unsigned N>
class ClusterBus : public CacheBus {
    std::array<uint64_t,4*N> walks{};
public:
    uint64_t pte(unsigned h, bool code, uint64_t addr) {
        uint64_t result = word(addr);
        if (tracing) {
            unsigned i = h*4 + (code ? 0 : 2);
            walks[i] = addr + 1;
            walks[i+1] = result;
        }
        return result;
    }
    void hart(unsigned h, bool last, const auto &s, const auto &p, const auto &b,
              uint64_t flushed, const auto &wb, const auto &x, const auto &f) {
        const uint64_t fields[] = {
            s.cycle_count, s.instret_count, s.next_fetch_pc, s.if_id_valid, s.id_ex_valid,
            s.ex_mem_valid, s.mem_wb_valid, s.muldiv_busy, s.muldiv_remaining, s.fpu_busy,
            s.fflags, s.frm, s.error_pending, s.error_code, s.error_pc, s.error_inst, s.error_value,
            p.hartid, p.mode, p.status, p.satp, p.medeleg, p.mideleg, p.mie, p.mip, p.mtvec,
            p.stvec, p.mscratch, p.sscratch, p.mepc, p.sepc, p.mcause, p.scause, p.mtval, p.stval,
            p.mcounteren, p.scounteren, p.mfiom, p.sfiom,
            b.prediction_count, b.misprediction_count, b.btb_hit_count, flushed,
            wb.valid, wb.pc, wb.inst, wb.writes_rd, wb.writes_frd, wb.rd, wb.wb_data
        };
        block("core", fields, h);
        block("x", x, h);
        block("f", f, h);
        if (last) {
            std::printf("hart=%u mode=%u satp=%llx pc=%llx mcause=%llx epc=%llx tval=%llx retired=%llu\n",
                        unsigned(p.hartid), unsigned(p.mode), (unsigned long long)p.satp,
                        (unsigned long long)s.next_fetch_pc, (unsigned long long)p.mcause,
                        (unsigned long long)p.mepc, (unsigned long long)p.mtval,
                        (unsigned long long)s.instret_count);
        }
    }
    void run(auto reset, auto step, auto stats, auto sample) {
        open_trace();
        load();
        reset();
        auto snapshot = [&](bool last) {
            cache_state(stats(), last);
            if (tracing) {
                block("pte", walks);
                walks = {};
            }
            [&]<size_t... I>(std::index_sequence<I...>) {
                (sample(std::integral_constant<size_t,I>{}, last), ...);
            }(std::make_index_sequence<N>{});
        };
        if (tracing) snapshot(false);
        const auto start = std::chrono::steady_clock::now();
        for (;;) {
            step();
            edge();
            bool done = true;
            for (unsigned h = 0; h < N; ++h) done &= word(0x10e00 + 64*h) != 0;
            if (done || cycles == 1000000) break;
            if (tracing) snapshot(false);
        }
        const auto elapsed = std::chrono::steady_clock::now() - start;
        if (std::getenv("RV_TIMING"))
            std::printf("TIMING cycles=%u ns=%lld\n", cycles,
                        (long long)std::chrono::duration_cast<std::chrono::nanoseconds>(elapsed).count());
        snapshot(true);
        report(stats());
        close_trace();
        dump();
        if (cycles == 1000000) std::exit(3);
    }
};
