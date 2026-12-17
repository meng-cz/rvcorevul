#pragma once

#include <array>
#include <chrono>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <fstream>

class CoreMarkHarness {
public:
    static constexpr uint64_t MemoryBytes = 128ULL * 1024ULL;
    static constexpr uint64_t DoneAddress = 0x10000000ULL;

    size_t load_image() {
        const char *bin_path = std::getenv("COREMARK_BIN");
        if (bin_path == nullptr || bin_path[0] == '\0') {
            std::fprintf(stderr, "COREMARK_BIN is required and must name an RV64IM flat binary\n");
            std::exit(2);
        }

        std::ifstream input(bin_path, std::ios::binary | std::ios::ate);
        if (!input) {
            std::fprintf(stderr, "cannot open COREMARK_BIN: %s\n", bin_path);
            std::exit(2);
        }
        std::streamsize file_size = input.tellg();
        if (file_size <= 0 || static_cast<uint64_t>(file_size) > MemoryBytes) {
            std::fprintf(stderr,
                         "COREMARK_BIN size must be in the range 1..%llu bytes; got %lld\n",
                         static_cast<unsigned long long>(MemoryBytes),
                         static_cast<long long>(file_size));
            std::exit(2);
        }
        input.seekg(0, std::ios::beg);
        memory.fill(0);
        if (!input.read(reinterpret_cast<char *>(memory.data()), file_size)) {
            std::fprintf(stderr, "failed to read COREMARK_BIN: %s\n", bin_path);
            std::exit(2);
        }

        return static_cast<size_t>(file_size);
    }

    uint8_t image_byte(size_t offset) const {
        return memory[offset];
    }

    uint64_t read_word(uint64_t addr) const {
        check_word_address(addr);
        uint64_t value = 0;
        for (uint32_t lane = 0; lane < 8U; ++lane) {
            value |= static_cast<uint64_t>(memory[addr + lane]) << (lane * 8U);
        }
        return value;
    }

    void write_word(uint64_t addr, uint64_t value, uint8_t mask) {
        check_word_address(addr);
        for (uint32_t lane = 0; lane < 8U; ++lane) {
            if ((mask & (1U << lane)) != 0U) {
                memory[addr + lane] = static_cast<uint8_t>(value >> (lane * 8U));
            }
        }
    }

    void complete(bool write, uint64_t value, uint8_t mask) {
        if (write) {
            observed_magic = value;
            observed_wmask = mask;
            done = mask == 0xffU && value == DoneMagic;
            bad_completion = !done;
        }
    }

    void run(auto reset, auto advance, auto status, auto branch_status) {
        done = false;
        bad_completion = false;
        observed_magic = 0;
        observed_wmask = 0;
        reset();

        uint64_t simulated_cycles = 0;
        const auto wall_start = std::chrono::steady_clock::now();
        while (!done && !bad_completion && simulated_cycles < MaxCycles) {
            advance();
            ++simulated_cycles;
            auto core_status = status();
            if (core_status.error_pending) {
                std::fprintf(stderr,
                             "CoreMark core error code=%u pc=0x%016llx inst=0x%08x value=0x%016llx\n",
                             static_cast<unsigned>(core_status.error_code),
                             static_cast<unsigned long long>(core_status.error_pc),
                             static_cast<unsigned>(core_status.error_inst),
                             static_cast<unsigned long long>(core_status.error_value));
                std::exit(1);
            }
        }
        const auto wall_stop = std::chrono::steady_clock::now();

        if (bad_completion) {
            std::fprintf(stderr,
                         "invalid CoreMark completion write: wmask=0x%02x wdata=0x%016llx\n",
                         observed_wmask,
                         static_cast<unsigned long long>(observed_magic));
            std::exit(1);
        }
        if (!done) {
            std::fprintf(stderr,
                         "CoreMark did not complete within %llu simulated cycles\n",
                         static_cast<unsigned long long>(MaxCycles));
            std::exit(1);
        }

        const double wall_seconds =
            std::chrono::duration<double>(wall_stop - wall_start).count();
        const double cycles_per_second =
            wall_seconds > 0.0 ? static_cast<double>(simulated_cycles) / wall_seconds : 0.0;
        auto final_status = status();
        auto final_branch_stats = branch_status();
        if (final_status.cycle_count != simulated_cycles) {
            std::fprintf(stderr,
                         "cycle accounting mismatch: local=%llu core=%llu\n",
                         static_cast<unsigned long long>(simulated_cycles),
                         static_cast<unsigned long long>(final_status.cycle_count));
            std::exit(1);
        }

        const double cpi = final_status.instret_count > 0ULL
                               ? static_cast<double>(simulated_cycles) /
                                     static_cast<double>(final_status.instret_count)
                               : 0.0;
        const double branch_accuracy = final_branch_stats.prediction_count > 0ULL
                                           ? 1.0 - static_cast<double>(final_branch_stats.misprediction_count) /
                                                       static_cast<double>(final_branch_stats.prediction_count)
                                           : 0.0;

        std::printf(
            "COREMARK_SIM_RESULT cycles=%llu wall_seconds=%.9f cycles_per_wall_second=%.3f "
            "instret=%llu cpi=%.6f branch_predictions=%llu branch_mispredictions=%llu "
            "btb_hits=%llu branch_accuracy=%.6f magic=0x%016llx\n",
            static_cast<unsigned long long>(simulated_cycles),
            wall_seconds,
            cycles_per_second,
            static_cast<unsigned long long>(final_status.instret_count),
            cpi,
            static_cast<unsigned long long>(final_branch_stats.prediction_count),
            static_cast<unsigned long long>(final_branch_stats.misprediction_count),
            static_cast<unsigned long long>(final_branch_stats.btb_hit_count),
            branch_accuracy,
            static_cast<unsigned long long>(observed_magic));
    }

private:
    static constexpr uint64_t DoneMagic = 0x434f52454d41524bULL;
    static constexpr uint64_t MaxCycles = 1000000000ULL;

    std::array<uint8_t, MemoryBytes> memory{};
    bool done = false;
    bool bad_completion = false;
    uint64_t observed_magic = 0;
    uint8_t observed_wmask = 0;

    static void check_word_address(uint64_t addr) {
        if ((addr & 7ULL) != 0ULL || addr >= MemoryBytes) {
            std::fprintf(stderr,
                         "CoreMark data access is unaligned or outside the 128 KiB memory: 0x%016llx\n",
                         static_cast<unsigned long long>(addr));
            std::exit(1);
        }
    }
};
