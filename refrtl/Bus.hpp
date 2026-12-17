#pragma once
#include "../test/CoreHarness.hpp"

// Shared memory, timing and verification for both executables. The trace is
// local to one comparison. Serialize individual fields, never C++ padding.
class Bus : public Harness {
    bool stall_fetch = std::getenv("REF_IF_STALL") != nullptr;
    bool reading = false;
    uint64_t read_addr = 0;
    std::ofstream trace;
    std::ifstream reference;
    struct Requests {
        uint64_t ipte, dpte, fetch, addr, write, value, mask, done, data, inst, fetched;
    } req{};
    bool check = false;
    uint64_t snapshots = 0;

    void compare(const auto &s, const auto &p, const auto &b, uint64_t flushed,
                 const auto &wb, const auto &x, const auto &f) {
        const uint64_t fields[] = {
            s.cycle_count, s.instret_count, s.next_fetch_pc, s.if_id_valid, s.id_ex_valid,
            s.ex_mem_valid, s.mem_wb_valid, s.muldiv_busy, s.muldiv_remaining, s.fpu_busy,
            s.fflags, s.frm, s.error_pending, s.error_code, s.error_pc, s.error_inst, s.error_value,
            p.hartid, p.mode, p.status, p.satp, p.medeleg, p.mideleg, p.mie, p.mip, p.mtvec,
            p.stvec, p.mscratch, p.sscratch, p.mepc, p.sepc, p.mcause, p.scause, p.mtval, p.stval,
            p.mcounteren, p.scounteren, p.mfiom, p.sfiom,
            b.prediction_count, b.misprediction_count, b.btb_hit_count, flushed,
            wb.valid, wb.pc, wb.inst, wb.writes_rd, wb.writes_frd, wb.rd, wb.wb_data,
            req.ipte, req.dpte, req.fetch, req.addr, req.write, req.value, req.mask, req.done,
            req.data, req.inst, req.fetched
        };
        auto block = [&](const char *name, const uint64_t *values, size_t size) {
            if (trace.is_open()) {
                if (!trace.write(reinterpret_cast<const char *>(values), size*8)) std::abort();
                return;
            }
            uint64_t expected[64];
            if (size > 64 || !reference.read(reinterpret_cast<char *>(expected), size*8)) {
                std::fprintf(stderr, "Missing reference at tick %llu\n", (unsigned long long)ticks());
                std::exit(1);
            }
            for (size_t i = 0; i < size; ++i) if (values[i] != expected[i]) {
                std::fprintf(stderr, "Tick %llu pc=%llx %s[%zu] sim=%llx sv=%llx\n",
                    (unsigned long long)ticks(), (unsigned long long)s.next_fetch_pc, name, i,
                    (unsigned long long)expected[i], (unsigned long long)values[i]);
                std::exit(1);
            }
        };
        block("state", fields, std::size(fields));
        block("x", x.data(), 32);
        block("f", f.data(), 32);
        ++snapshots;
        req = {};
    }

public:
    bool instruction(uint64_t addr, uint32_t &bits) {
        if (addr & 3) std::abort();
        bool done = !stall_fetch || (ticks() % 7 > 1 && ticks() % 11 != 0);
        bits = done ? fetch(addr) : 0;
        if (check) {
            req.fetch = addr + 1; // Zero encodes an idle bus.
            req.inst = bits;
            req.fetched = done;
        }
        return done;
    }
    uint64_t entry(bool code, uint64_t addr) {
        if (check) (code ? req.ipte : req.dpte) = addr + 1;
        return pte(addr);
    }
    bool access_data(uint64_t addr, bool write, uint64_t value, uint8_t mask, uint64_t &data) {
        bool done = false;
        data = 0;
        if (reading) {
            if (write || read_addr != addr) std::abort();
            uint8_t id = 0;
            done = response(id, data);
            reading = !done;
        } else if (access(addr, write, value, mask, 0)) {
            read_addr = addr;
            reading = !write;
            done = write;
        }
        if (check) {
            req.addr = addr + 1;
            req.write = write;
            req.value = value;
            req.mask = mask;
            req.done = done;
            req.data = data;
        }
        return done;
    }

    void run(auto reset, auto step, auto status, auto privilege, auto predictor,
             auto squash, auto commit, auto regs, auto fpregs) {
        if (const char *path = std::getenv("REF_RECORD")) trace.open(path, std::ios::binary);
        if (const char *path = std::getenv("REF_CHECK")) reference.open(path, std::ios::binary);
        if (!trace || !reference || (trace.is_open() && reference.is_open())) std::exit(2);
        check = trace.is_open() || reference.is_open();
        auto observe = [&]() {
            if (check) compare(status(), privilege(), predictor(), squash(), commit(), regs(), fpregs());
        };
        auto init = [&]() { reset(); observe(); };
        auto cycle = [&]() { advance(); step(); observe(); };
        if (setup()) {
            coremark.run(init, cycle, status, predictor);
            if (const char *path = std::getenv("OOO_DUMP")) {
                std::ofstream dump(path, std::ios::binary);
                for (size_t i = 0; i < CoreMarkHarness::MemoryBytes; ++i)
                    dump.put(static_cast<char>(coremark.image_byte(i)));
                if (!dump.flush()) std::exit(2);
            }
        } else {
            init();
            const auto start = std::chrono::steady_clock::now();
            while (!finished(status(), privilege())) cycle();
            const auto elapsed = std::chrono::steady_clock::now() - start;
            if (std::getenv("RV_TIMING"))
                std::printf("TIMING cycles=%llu ns=%lld\n", (unsigned long long)ticks(),
                            (long long)std::chrono::duration_cast<std::chrono::nanoseconds>(elapsed).count());
            dump(status(), regs(), fpregs());
        }
        if (check) {
            if (snapshots != ticks()+1 || (reference.is_open() && reference.peek() != EOF)) std::exit(1);
            if (trace.is_open() && !trace.flush()) std::exit(1);
            if (reference.is_open()) std::fprintf(stderr, "MATCH %llu cycles\n", (unsigned long long)ticks());
        }
        if (const char *path = std::getenv("REF_FINAL")) {
            if (check) std::exit(2);
            trace.open(path, std::ios::binary);
            if (!trace) std::exit(2);
            compare(status(), privilege(), predictor(), squash(), commit(), regs(), fpregs());
            if (!trace.flush()) std::exit(2);
        }
        report_inorder(status(), squash());
    }
};
