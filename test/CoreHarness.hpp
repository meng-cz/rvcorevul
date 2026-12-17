#pragma once
#include "CoreMarkHarness.hpp"
#include <string>

// JSON vectors have separate instruction and data spaces. Programs and
// CoreMark use one image so a retired store is visible after FENCE.I.
class Harness {
    static constexpr size_t limit = CoreMarkHarness::MemoryBytes;
    std::array<uint8_t, limit> code{}, data{};
    bool privileged = false;
    uint64_t irq_mask = 0, irq_begin = 0, irq_end = 0;
    bool benchmark = false, split = false;
    uint32_t rng = 0;
    struct Read {
        uint64_t due = 0;
        uint64_t value = 0;
        uint64_t sequence = 0;
    };
    std::array<Read, 4> pending{};
    uint64_t cycle = 0, retries = 0, reads = 0, writes = 0, peak = 0, reordered = 0;
    uint64_t latency = 2, jitter = 0, first_delay = 0, reject_writes = 0;
    uint64_t device = 0, io_count = 0;
    uint32_t read_limit = pending.size();
    uint8_t response_id = 0;
    uint64_t response_data = 0;
    bool ready = false;
    std::ofstream trace;

    void record(char kind, uint8_t id, uint64_t address) {
        if (trace.is_open()) trace << cycle << ' ' << kind << ' ' << unsigned(id) << ' ' << address << '\n';
    }

    uint32_t random() {
        rng ^= rng << 13;
        rng ^= rng >> 17;
        rng ^= rng << 5;
        return rng;
    }

    static uint32_t option(const char *name, uint32_t fallback) {
        const char *s = std::getenv(name);
        return s ? std::strtoul(s, nullptr, 0) : fallback;
    }

    static void load(const char *path, auto &memory) {
        std::ifstream input(path, std::ios::binary | std::ios::ate);
        auto size = input.tellg();
        if (size < 0 || size > std::streamoff(limit) ||
            !input.seekg(0).read(reinterpret_cast<char *>(memory.data()), size)) {
            std::fprintf(stderr, "Cannot load %s into 128 KiB\n", path);
            std::exit(2);
        }
    }

public:
    CoreMarkHarness coremark;

    uint64_t ticks() const { return cycle; }

    bool setup() {
        const char *image = std::getenv("OOO_IMAGE");
        benchmark = !image;
        privileged = option("OOO_PRIV", 0) != 0;
        irq_mask = option("OOO_IRQ", 0);
        irq_begin = option("OOO_IRQ_BEGIN", 0);
        irq_end = option("OOO_IRQ_END", 100000);
        if (const char *path = std::getenv("OOO_TRACE")) {
            trace.open(path);
            if (!trace) {
                std::fprintf(stderr, "Cannot open memory trace %s\n", path);
                std::exit(2);
            }
        }
        rng = option("OOO_SEED", 0);
        latency = option("OOO_LATENCY", 2);
        jitter = option("OOO_JITTER", rng ? 9 : 0);
        first_delay = option("OOO_SLOW_FIRST", 0);
        reject_writes = option("OOO_BLOCK_WRITES", 0);
        read_limit = option("OOO_READ_LIMIT", pending.size());
        if (!latency || !read_limit || read_limit > pending.size()) {
            std::fprintf(stderr, "Expected OOO_LATENCY >= 1 and OOO_READ_LIMIT in 1..4\n");
            std::exit(2);
        }
        if (benchmark) coremark.load_image();
        else {
            load(image, code);
            if (const char *initial = std::getenv("OOO_DATA")) {
                load(initial, data);
                split = true;
            } else data = code;
        }
        return benchmark;
    }

    uint64_t interrupts() const {
        return cycle >= irq_begin && cycle < irq_end ? irq_mask : 0;
    }

    uint64_t pte(uint64_t addr) const {
        if ((addr & 7) || addr >= limit) std::abort();
        uint64_t word = 0;
        for (unsigned i = 0; i < 8; ++i) {
            uint64_t byte = benchmark ? coremark.image_byte(addr+i) : data[addr+i];
            word |= byte << (8*i);
        }
        return word;
    }

    bool finished(const auto &s, const auto &p) const {
        if (cycle >= 100000) {
            std::fprintf(stderr, "Timeout at pc=%llx mode=%u mcause=%llx mepc=%llx mtval=%llx "
                         "scause=%llx sepc=%llx stval=%llx\n",
                         (unsigned long long)s.next_fetch_pc, unsigned(p.mode),
                         (unsigned long long)p.mcause, (unsigned long long)p.mepc,
                         (unsigned long long)p.mtval, (unsigned long long)p.scause,
                         (unsigned long long)p.sepc, (unsigned long long)p.stval);
            std::exit(1);
        }
        return s.error_pending && (!privileged || (p.mode == 3 && p.mcause == 3));
    }

    uint64_t fetch(uint64_t pc) const {
        // A speculative fetch outside RAM returns illegal bytes, never a host trap.
        uint64_t bytes = 0;
        if (pc >= limit) return 0;
        for (unsigned i = 0; i < 8 && pc + i < limit && (pc & 4095) + i < 4096; ++i) {
            uint8_t b = benchmark ? coremark.image_byte(pc+i) : (split ? code : data)[pc+i];
            bytes |= uint64_t(b) << (8*i);
        }
        return bytes;
    }

    // Select the return before either bus callback runs. This makes both
    // occupancy and the response independent of simulator callback order.
    void advance() {
        ++cycle;
        if (ready) {
            std::fprintf(stderr, "LSU failed to consume a ready response\n");
            std::exit(1);
        }
        ready = select_response(response_id, response_data);
    }

    bool response(uint8_t &id, uint64_t &value) {
        id = response_id;
        value = response_data;
        bool valid = ready;
        ready = false;
        return valid;
    }

    // Return at most one ready read. Prefer the newest on ties. Reads take
    // their snapshots at acceptance, independent of later writes.
    bool select_response(uint8_t &id, uint64_t &value) {
        id = 0;
        value = 0;
        bool valid = false;
        for (unsigned i = 0; i < pending.size(); ++i) {
            const auto &r = pending[i];
            if (r.due && r.due <= cycle && (!valid || r.sequence > pending[id].sequence)) {
                valid = true;
                id = i;
            }
        }
        if (valid) {
            for (const Read &r : pending) {
                if (r.due && r.sequence < pending[id].sequence) {
                    ++reordered;
                    break;
                }
            }
            record('R', id, 0);
            value = pending[id].value;
            pending[id] = {};
        }
        return valid;
    }

    bool access(uint64_t addr, bool write, uint64_t value, uint8_t mask, uint8_t id) {
        uint64_t out = 0;
        if (write && reject_writes) {
            --reject_writes;
            ++retries;
            return false;
        }
        unsigned used = 0;
        for (const Read &r : pending) used += r.due != 0;
        if ((!write && used >= read_limit) || (random() & 1)) {
            ++retries;
            return false;
        }
        record(write ? 'S' : 'L', id, addr);
        if (addr == CoreMarkHarness::DoneAddress) {
            if (used) {
                std::fprintf(stderr, "MMIO issued with outstanding reads\n");
                std::exit(1);
            }
            ++io_count;
            if (benchmark) coremark.complete(write, value, mask);
            else if (!write) out = device;
            else {
                for (unsigned i = 0; i < 8; ++i) {
                    uint64_t lane = 255ULL << (8*i);
                    if (mask & (1U << i)) device = (device & ~lane) | (value & lane);
                }
            }
        } else if ((addr & 7) || addr >= limit) {
            std::fprintf(stderr, "Unexpected access at 0x%llx\n", (unsigned long long)addr);
            std::exit(1);
        } else if (benchmark) {
            out = coremark.read_word(addr);
            if (write) coremark.write_word(addr, value, mask);
        } else {
            for (unsigned i = 0; i < 8; ++i) {
                out |= uint64_t(data[addr+i]) << (8*i);
                if (write && (mask & (1U << i))) data[addr+i] = value >> (8*i);
            }
        }
        if (write) ++writes;
        else {
            if (id >= pending.size() || pending[id].due) {
                std::fprintf(stderr, "Invalid or reused read ID %u\n", unsigned(id));
                std::exit(1);
            }
            uint64_t delay = latency + (reads == 0 ? first_delay : 0);
            if (jitter) delay += random() % jitter;
            pending[id] = {cycle + delay, out, ++reads};
            if (peak < used + 1) peak = used + 1;
        }
        return true;
    }

    void dump(const auto &s, const auto &x, const auto &f) const {
        if (!s.error_pending) {
            std::fprintf(stderr, "Timeout at fetch PC 0x%llx\n", (unsigned long long)s.next_fetch_pc);
            std::exit(1);
        }
        const char *path = std::getenv("OOO_DUMP");
        if (!path || !std::ofstream(path, std::ios::binary).write(
                reinterpret_cast<const char *>(data.data()), data.size())) std::exit(2);
        std::printf("TRAP %u %llu %u %llu %u %u\n", unsigned(s.error_code),
                    (unsigned long long)s.error_pc, s.error_inst, (unsigned long long)s.error_value,
                    unsigned(s.fflags), unsigned(s.frm));
        for (const auto &regs : {x, f}) {
            std::printf("REG");
            for (auto value : regs) std::printf(" %016llx", (unsigned long long)value);
            std::printf("\n");
        }
    }

    void report_inorder(const auto &s, uint64_t squash) const {
        if (pending[0].due) std::abort();
        std::printf("Inorder cycles=%llu instret=%llu squashed=%llu retries=%llu "
                    "reads=%llu writes=%llu io=%llu peak=%llu\n",
                    (unsigned long long)s.cycle_count, (unsigned long long)s.instret_count,
                    (unsigned long long)squash, (unsigned long long)retries, (unsigned long long)reads,
                    (unsigned long long)writes, (unsigned long long)io_count, (unsigned long long)peak);
    }

    void report_frontend(const auto &p) const {
        std::printf("BPU predictions=%llu misses=%llu hits=%llu "
                    "conditional=%llu direction_misses=%llu indirect=%llu "
                    "indirect_misses=%llu returns=%llu ras_used=%llu "
                    "ras_misses=%llu tagged_hits=%llu longest=%llu "
                    "alternate=%llu allocations=%llu recoveries=%llu\n",
                    (unsigned long long)p.total.prediction_count, (unsigned long long)p.total.misprediction_count,
                    (unsigned long long)p.total.btb_hit_count, (unsigned long long)p.conditional,
                    (unsigned long long)p.direction_misses, (unsigned long long)p.indirect,
                    (unsigned long long)p.indirect_misses, (unsigned long long)p.returns,
                    (unsigned long long)p.ras_used, (unsigned long long)p.ras_misses,
                    (unsigned long long)p.tagged_hits, (unsigned long long)p.longest,
                    (unsigned long long)p.alternate, (unsigned long long)p.allocations,
                    (unsigned long long)p.recoveries);
    }

    void report(const auto &s, uint64_t issue, uint64_t retire, uint64_t bypass,
                uint64_t squash, uint64_t stale, const auto &lsu) const {
        for (const Read &r : pending) {
            if (r.due) {
                std::fprintf(stderr, "Stopped with pending memory responses\n");
                std::exit(1);
            }
        }
        std::printf("LSU reads=%llu writes=%llu peak=%llu reordered=%llu io=%llu "
                    "speculative=%llu forwarded=%llu merged=%llu blocked=%llu "
                    "discarded=%llu buffered=%llu full=%llu\n",
                    (unsigned long long)reads, (unsigned long long)writes,
                    (unsigned long long)peak, (unsigned long long)reordered, (unsigned long long)io_count,
                    (unsigned long long)lsu.speculative, (unsigned long long)lsu.forwarded,
                    (unsigned long long)lsu.merged, (unsigned long long)lsu.blocked,
                    (unsigned long long)lsu.stale, (unsigned long long)lsu.buffered,
                    (unsigned long long)lsu.full);
        std::printf("OOO cycles=%llu instret=%llu dual_issue=%llu dual_retire=%llu "
                    "bypasses=%llu squashed=%llu stale=%llu retries=%llu\n",
                    (unsigned long long)s.cycle_count, (unsigned long long)s.instret_count,
                    (unsigned long long)issue, (unsigned long long)retire,
                    (unsigned long long)bypass, (unsigned long long)squash,
                    (unsigned long long)stale, (unsigned long long)retries);
    }
};
