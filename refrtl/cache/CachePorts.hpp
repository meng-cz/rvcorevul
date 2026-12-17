#pragma once
#include "../Ports.hpp"
#include "ClusterBus.hpp"

struct CacheAccess {
    uint64_t addr, data;
    uint8_t width;
    bool store, atomic;
    uint8_t kind;
};

struct CoherenceStats {
    uint64_t i_fills, d_hits, d_misses, invalidations, l2_hits, l2_misses;
    uint64_t replacements, writes, sc_success, sc_fail, amo, contention;
};

inline CoherenceStats read_counts(const auto &p) {
    return {field<64,704>(p), field<64,640>(p), field<64,576>(p), field<64,512>(p),
            field<64,448>(p), field<64,384>(p), field<64,320>(p), field<64,256>(p),
            field<64,192>(p), field<64,128>(p), field<64,64>(p), field<64,0>(p)};
}

inline CacheAccess read_op(const auto &p) {
    return {field<64,82>(p), field<64,18>(p), uint8_t(field<8,10>(p)),
            bool(field<1,9>(p)), bool(field<1,8>(p)), uint8_t(field<8,0>(p))};
}

inline void respond(auto &dut, CacheBus &bus) {
    if (dut.backing_read) {
        Line line = bus.read(dut.backing_base);
        std::memcpy(&dut.backing_data[0], line.data(), sizeof(line));
    }
    if (dut.device_valid) dut.device_data = bus.device(read_op(dut.device_op));
}

// Sample the merged line after the RAM response has settled, including
// on a write-allocate miss. The shared driver commits it after this edge.
inline void rise(auto &dut, CacheBus &bus) {
    if (dut.backing_write) {
        Line line;
        std::memcpy(line.data(), &dut.backing_updated[0], sizeof(line));
        bus.write(dut.backing_base, line);
    }
    dut.clk = 1;
    dut.eval();
}

inline void reset_cache(auto &dut) {
    dut.rst = 1;
    dut.clk = 0;
    dut.device_data = 0;
    for (unsigned i = 0; i < 16; ++i) dut.backing_data[i] = 0;
    dut.eval();
    dut.clk = 1;
    dut.eval();
    dut.rst = 0;
    dut.eval();
}
