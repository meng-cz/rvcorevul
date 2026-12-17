#include "VCoherentCache.h"
#include "CachePorts.hpp"
#include "CacheUnit.hpp"

static void drive_op(auto &p, const CacheAccess &op) {
    p[0] = op.kind | (op.atomic << 8) | (op.store << 9) | (op.width << 10) | (op.data << 18);
    p[1] = op.data >> 14;
    p[2] = (op.data >> 46) | (op.addr << 18);
    p[3] = op.addr >> 14;
    p[4] = op.addr >> 46;
}

int main() {
    VerilatedContext context;
    context.threads(1);
    VCoherentCache dut(&context);
    CacheUnit bus;
    auto step = [&](auto &p) {
        dut.clk = 0;
        for (int h = 0; h < 2; ++h) {
            dut.i_valid[h] = p[h].fetch;
            dut.i_addr[h] = p[h].pc;
            dut.d_valid[h] = p[h].data;
            drive_op(dut.d_op[h], p[h].op);
        }
        respond(dut, bus);
        dut.eval();
        for (int h = 0; h < 2; ++h) {
            if (p[h].fetch) {
                p[h].i_done = dut.i_done[h];
                p[h].bytes = dut.i_bytes[h];
            }
            if (p[h].data) {
                p[h].d_done = dut.d_done[h];
                p[h].value = dut.d_value[h];
            }
        }
        rise(dut, bus);
    };
    bus.run<CacheAccess>([&] { reset_cache(dut); }, step, [&] { return read_counts(dut.stats); });
    dut.final();
}
