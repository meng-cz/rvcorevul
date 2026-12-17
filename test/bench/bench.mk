# Both backends use the same UTB, C++ compiler, host ISA and release flags.
BENCH_CXX ?= clang++
BENCH_FLAGS := -std=c++20 -O3 -march=native -DNDEBUG
BENCH_DIR := build/bench
BENCH_TOP_inorder := CorePipeline
BENCH_TOP_ooo := CoreOOO
BENCH_TOP_inorder-2 := InOrderCluster
BENCH_TOP_ooo-2 := OooCluster
BENCH_CONFIGS := inorder ooo inorder-2 ooo-2
BENCH_SIM := $(addprefix $(BENCH_DIR)/,$(addsuffix /sim/test,$(BENCH_CONFIGS)))
BENCH_RTL := $(addprefix $(BENCH_DIR)/,$(addsuffix /rtl/test,$(BENCH_CONFIGS)))
BENCH_SOURCES := $(wildcard src/*.uh src/*/*.vul test/*/Main.utb test/*.hpp) test/cache/ClusterMain.utb test/bench/bench.mk
BENCH_TOP = $(BENCH_TOP_$*)
BENCH_MAIN = $(if $(filter %-2,$*),-m test/cache/ClusterMain.utb -t src/cache/$(BENCH_TOP).vul -p src,-m test/$*/Main.utb)
BENCH_HEADER = $(if $(filter %-2,$*),chrono,$(CURDIR)/test/CoreHarness.hpp)
BENCH_ARGS ?=

.PHONY: bench-build bench-sim bench-speed
bench-sim: $(BENCH_SIM)
bench-build: $(BENCH_SIM) $(BENCH_RTL)
bench-speed: bench-build
	$(PYTHON) test/bench/speed.py --bench-dir "$(BENCH_DIR)" --cross "$(OOO_CROSS)" $(BENCH_ARGS)

$(BENCH_SIM): $(BENCH_DIR)/%/sim/test: $(BENCH_SOURCES) $(VULTOOLS)/vulsimgen $(wildcard $(VULTOOLS)/vullib/*)
	"$(VULTOOLS)/vulsimgen" $(BENCH_MAIN) -l "$(VULTOOLS)/vullib" -o "$(@D)" -f
	$(BENCH_CXX) $(BENCH_FLAGS) -include "$(BENCH_HEADER)" -I"$(@D)" "$(@D)/main.cpp" -o "$@"

$(BENCH_RTL): $(BENCH_DIR)/%/rtl/test: $(BENCH_SOURCES) $(VULTOOLS)/vulrtlgen $(wildcard $(VULTOOLS)/vullib/*)
	"$(VULTOOLS)/vulrtlgen" $(BENCH_MAIN) -l "$(VULTOOLS)/vullib" -o "$(@D)" -f -j "$(RTL_JOBS)"
	cd "$(@D)" && $(VERILATOR) -O3 --cc --exe --threads 1 --top-module $(BENCH_TOP)_sim_top \
	    --output-split 16000 --output-split-cfuncs 300 -CFLAGS "$(BENCH_FLAGS)" \
	    $$(find . -name '*.sv' -not -path './obj_dir/*' | sort) ./VulTestMain.cpp
	+MAKEFLAGS= $(MAKE) -C "$(@D)/obj_dir" -f V$(BENCH_TOP)_sim_top.mk -j "$(RTL_JOBS)" \
	    CXX="$(BENCH_CXX)" OPT_FAST=-O3 OPT_SLOW=-O3 OPT_GLOBAL=-O3 \
	    --eval='VulTestMain.o: CPPFLAGS += -include $(BENCH_HEADER)'
	ln -sf "obj_dir/V$(BENCH_TOP)_sim_top" "$@"
