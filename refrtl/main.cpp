#include "VCore.h"
#include "Bus.hpp"
#include "Ports.hpp"

int main() {
    VerilatedContext context;
    context.threads(1);
    VCore core(&context);
    Bus bus;
    auto reset = [&] {
        core.interrupts = 0;
        core.i_done = 1;
        core.d_done = 0;
        core.i_inst = core.d_rdata = core.ipte_data = core.dpte_data = 0;
        core.rst = 1;
        core.clk = 0;
        core.eval();
        core.clk = 1;
        core.eval();
        core.rst = 0;
        core.eval();
    };
    auto step = [&] {
        // eval() at the previous rising edge also settled the next requests.
        // Re-evaluate only when a response may change a later address.
        core.clk = 0;
        if (core.interrupts != bus.interrupts()) {
            core.interrupts = bus.interrupts();
            core.eval();
        }
        if (core.dpte_valid) {
            core.dpte_data = bus.entry(false, core.dpte_addr);
            core.eval();
        }
        if (core.d_valid) {
            uint64_t data;
            core.d_done = bus.access_data(core.d_addr, core.d_write, core.d_wdata, core.d_wmask, data);
            core.d_rdata = data;
            core.eval();
        }
        if (core.ipte_valid) {
            core.ipte_data = bus.entry(true, core.ipte_addr);
            core.eval();
        }
        if (core.i_valid) {
            uint32_t bits;
            core.i_done = bus.instruction(core.i_addr, bits);
            core.i_inst = bits;
        }
        core.eval();
        core.clk = 1;
        core.eval();
    };
    auto regs = [](const auto &port) {
        std::array<uint64_t,32> out;
        for (int i = 0; i < 32; i++) out[i] = port[i];
        return out;
    };
    bus.run(reset, step, [&] { return read_status(core.status); }, [&] { return read_csrs(core.csrs); },
            [&] { return read_stats(core.stats); }, [&] { return core.squashed; },
            [&] { return read_commit(core.commit); }, [&] { return regs(core.x); },
            [&] { return regs(core.f); });
    core.final();
}
