#pragma once
#include "ClusterBus.hpp"

// This test drives the four independent service calls rather than relying
// on a core to produce a particular pattern of simultaneous requests.
class CacheUnit : public CacheBus {
    void require(bool ok, const char *label) const {
        if (!ok) {
            std::fprintf(stderr, "Cache test cycle %u: %s\n", cycles, label);
            std::exit(1);
        }
    }
public:
    template<class Op>
    void run(auto reset, auto step, auto stats) {
        struct Port {
            bool fetch = false, data = false;
            uint64_t pc = 0;
            Op op{};
            bool i_done = false, d_done = false;
            uint64_t bytes = 0, value = 0;
        };
        std::array<Port,2> p{};
        open_trace();
        reset();
        cache_state(stats(), false);
        auto tick = [&] {
            for (auto &a : p) {
                a.i_done = a.d_done = false;
                a.bytes = a.value = 0;
            }
            step(p);
            edge();
            for (int h = 0; h < 2; ++h) {
                const auto &a = p[h];
                const uint64_t fields[] = {a.fetch, a.data, a.pc, a.op.addr, a.op.data, a.op.width,
                    a.op.store, a.op.atomic, a.op.kind, a.i_done, a.bytes, a.d_done, a.value};
                block("L1", fields, h);
            }
            cache_state(stats(), false);
        };
        auto access = [&](int h, uint64_t addr, uint8_t width, int kind = -1, uint64_t data = 0) {
            auto &a = p[h];
            a.data = true;
            a.op = Op{addr, data, width, kind == -2, kind >= 0, uint8_t(kind)};
            unsigned begin = cycles;
            do {
                tick();
                require(cycles-begin <= 6, "L1D arbitration bound");
            } while (!a.d_done);
            a.data = false;
            return a.value;
        };
        auto fetch = [&](int h, uint64_t pc) {
            auto &a = p[h];
            a.fetch = true;
            a.pc = pc;
            unsigned begin = cycles;
            do {
                tick();
                require(cycles-begin <= 8, "L1I refill bound");
            } while (!a.i_done);
            a.fetch = false;
            return a.bytes;
        };
        constexpr uint64_t pattern = 0x1122334455667788ULL;
        access(0, 0, 8, -2, pattern);
        require(cycles == 3 && stats().writes == 1 && stats().l2_misses == 1, "cold write allocation");
        require(fetch(0, 0) == pattern && fetch(1, 0) == pattern && access(1, 0, 8) == pattern,
                "read after merged refill");
        // Concurrent hit sees old bytes on the grant edge. The very next
        // lookup must miss. Hold off consuming the store response.
        p[0].data = true;
        p[0].op = Op{3, 0xaa, 1, true, false, 0};
        tick();
        p[0].data = false;
        p[1].fetch = true;
        tick();
        require(p[1].i_done && p[1].bytes == pattern && stats().invalidations == 3, "snoop edge");
        tick();
        require(!p[1].i_done, "stale instruction");
        p[1].pc = 512; // Abandon the miss before refill. No stale hit at the new PC.
        tick();
        require(!p[1].i_done && fetch(1, 512) == 0, "redirected fetch");
        p[0].data = true;
        tick();
        require(p[0].d_done && stats().writes == 2, "one response per store");
        p[0].data = false;
        require(fetch(0, 0) == 0x11223344aa667788ULL, "modified instruction");
        access(1, 2048, 8, -2, 9);
        auto misses = stats().l2_misses;
        access(0, 1, 1, -2, 0x11);
        require(stats().l2_misses == misses && access(1, 0, 8) == 0x11223344aa661188ULL,
                "publication after non-inclusive eviction");
        access(0, 8, 8, 2);
        access(0, 2056, 8);
        access(1, 16, 8, -2, 17);
        require(access(0, 8, 8, 3, 9) == 0 && access(0, 8, 8, 3, 7) == 1, "SC consumption");
        access(0, 8, 8, 2);
        access(1, 8, 8, -2, 9);
        require(access(0, 8, 8, 3, 5) == 1, "same-value store revokes reservation");
        access(0, 0x10000004, 4, -2, 0x9abcdef0);
        require(access(1, 0x10000000, 8) == 0x9abcdef000000000ULL, "device lanes");

        for (unsigned trial = 0; trial < 64; ++trial) {
            for (int h = 0; h < 2; ++h) {
                p[h].pc = 128 + h*64 + (trial%2)*512;
                p[h].op = Op{64, 1, 8, false, true, 0};
                p[h].fetch = p[h].data = true;
            }
            uint64_t total = 0;
            unsigned begin = cycles;
            do {
                tick();
                for (auto &a : p) {
                    if (a.i_done) a.fetch = false;
                    if (a.d_done) { total += a.value; a.data = false; }
                }
                require(cycles-begin <= 6, "four-port fairness");
            } while (p[0].fetch || p[0].data || p[1].fetch || p[1].data);
            require(total == 4*trial + 1, "simultaneous AMOADD results");
        }
        require(access(0, 64, 8) == 128 && stats().contention, "lost AMO");

        // Validate lanes and sign-sensitive AMOs against an independent
        // byte image. Aligned AMO.W can operate on either half of a word.
        std::array<uint8_t,4096> shadow{};
        auto load = [&](unsigned pos, unsigned width) {
            uint64_t v = 0;
            for (unsigned i = 0; i < width && (pos & 63)+i < 64; ++i)
                v |= uint64_t(shadow[pos+i]) << (8*i);
            return v;
        };
        uint64_t seed = 0x3141592653589793ULL;
        constexpr int kinds[] = {0, 1, 4, 8, 12, 16, 20, 24, 28};
        for (unsigned i = 0; i < 4096; ++i) {
            seed ^= seed << 13;
            seed ^= seed >> 7;
            seed ^= seed << 17;
            unsigned h = seed & 1, width = 1u << ((seed>>1) & 3);
            unsigned pos = ((seed>>3) & 4095) & ~(width-1);
            unsigned pc = pos & ~1u, aligned = pos & ~7u;
            uint64_t old = load(pos, width);
            uint64_t mask = ~0ULL >> (64-8*width);
            uint64_t value = (seed >> 16 | seed << 48) & mask;
            require(fetch(h^1, 4096+pc) == load(pc, 8) &&
                    access(h^1, 4096+aligned, 8) == load(aligned, 8), "random pre-write");
            if (width >= 4 && (seed & 0x8000)) {
                int kind = kinds[i%9];
                require(access(h, 4096+pos, width, kind, value) == old, "AMO old value");
                uint64_t sign = uint64_t(1) << (8*width-1);
                switch (kind) {
                    case 0: value += old; break;
                    case 1: break;
                    case 4: value ^= old; break;
                    case 8: value |= old; break;
                    case 12: value &= old; break;
                    case 16: value = std::min(old^sign, value^sign)^sign; break;
                    case 20: value = std::max(old^sign, value^sign)^sign; break;
                    case 24: value = std::min(old, value); break;
                    case 28: value = std::max(old, value); break;
                }
            } else access(h, 4096+pos, width, -2, value);
            for (unsigned j = 0; j < width; ++j) shadow[pos+j] = value >> (8*j);
            require(fetch(h^1, 4096+pc) == load(pc, 8) &&
                    access(h^1, 4096+aligned, 8) == load(aligned, 8) &&
                    word(4096+aligned) == load(aligned, 8), "random post-write");
        }
        if (std::getenv("CLUSTER_DUMP")) dump();
        close_trace();
        report(stats());
    }
};
