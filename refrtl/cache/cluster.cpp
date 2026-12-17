#include "VInOrderCluster.h"
#include "CachePorts.hpp"

int main() {
    VerilatedContext context;
    context.threads(1);
    VInOrderCluster dut(&context);
    ClusterBus<REF_HARTS> bus;
    auto reset = [&] {
        for (unsigned h = 0; h < REF_HARTS; ++h)
            dut.interrupts[h] = dut.ipte_data[h] = dut.dpte_data[h] = 0;
        reset_cache(dut);
    };
    auto step = [&] {
        // The arbiter and the D walkers issue from registered state. A D
        // fault may redirect IF, so settle its response before reading IPTE.
        dut.clk = 0;
        respond(dut, bus);
        bool translated = false;
        for (unsigned h = 0; h < REF_HARTS; ++h) {
            if (dut.dpte_valid[h]) {
                dut.dpte_data[h] = bus.pte(h, false, dut.dpte_addr[h]);
                translated = true;
            }
        }
        if (translated) dut.eval();
        for (unsigned h = 0; h < REF_HARTS; ++h)
            if (dut.ipte_valid[h]) dut.ipte_data[h] = bus.pte(h, true, dut.ipte_addr[h]);
        dut.eval();
        rise(dut, bus);
    };
    auto sample = [&](auto hart, bool last) {
        constexpr unsigned h = decltype(hart)::value;
        std::array<uint64_t,32> x, f;
        for (unsigned i = 0; i < 32; ++i) {
            x[i] = dut.x[h][i];
            f[i] = dut.f[h][i];
        }
        bus.hart(h, last, read_status(dut.status[h]), read_csrs(dut.csrs[h]),
                 read_stats(dut.stats[h]), dut.squashed[h], read_commit(dut.commit[h]), x, f);
    };
    bus.run(reset, step, [&] { return read_counts(dut.counts); }, sample);
    dut.final();
}
