VULTOOLS ?= $(if $(wildcard vultools/vulsimgen),vultools,../build)
VERILATOR ?= verilator
RTL_JOBS ?= 2
CXXFLAGS ?= -O2
ISATEST_DIR ?= $(CURDIR)/isatest
COREMARK_BIN ?= $(CURDIR)/coremark/build/coremark.bin
COREMARK_TOP ?= src/core/CoreDynamic.vul
PYTHON ?= python3

L1I_SETS ?= 32
L1D_SETS ?= 16
L2_SETS ?= 64
L1_L2_BEAT_BYTES ?= 16
L2_MEM_BEAT_BYTES ?= 16
L1_LOOKUP_CYCLES ?= 1
L2_LOOKUP_CYCLES ?= 4
REQUEST_CYCLES ?= 1
REFILL_CYCLES ?= 1
MEM_ACCESS_CYCLES ?= 20

CACHE_KEYS := L1I_SETS L1D_SETS L2_SETS L1_L2_BEAT_BYTES L2_MEM_BEAT_BYTES \
              L1_LOOKUP_CYCLES L2_LOOKUP_CYCLES REQUEST_CYCLES REFILL_CYCLES MEM_ACCESS_CYCLES
CACHE_ARGS := $(foreach key,$(CACHE_KEYS),"$(key)=$($(key))")
CACHE_GEOMETRY := i$(L1I_SETS)-d$(L1D_SETS)-l2-$(L2_SETS)-b$(L1_L2_BEAT_BYTES)-$(L2_MEM_BEAT_BYTES)
CACHE_TIMING := t$(L1_LOOKUP_CYCLES)-$(L2_LOOKUP_CYCLES)-$(REQUEST_CYCLES)-$(REFILL_CYCLES)-$(MEM_ACCESS_CYCLES)
CACHE_RUN_DIR := build/sim/coremark-cache/$(CACHE_GEOMETRY)-$(CACHE_TIMING)
CACHE_TESTS := test-cache test-cache-redirect

SIM_TESTS := test-isa test-predictor test-core-dynamic test-core-static test-illegal test-mdu test-fpu
RTL_TESTS := test-rtl-predictor test-rtl-mdu test-rtl-fpu test-rtl-cache test-rtl-isa
SIM_DIR = build/sim/$*
RTL_DIR := build/rtl

.PHONY: test test-rtl $(RTL_TESTS) perf $(SIM_TESTS) $(CACHE_TESTS) test-coremark test-coremark-cache coremark-cache-sweep coremark-bin rtl lint

test: $(SIM_TESTS) test-cache

test-predictor test-rtl-predictor: private UTB := test/core/PredictorMain.utb
test-isa test-rtl-isa: private UTB := test/isa/ISAMain.utb
test-isa test-rtl-isa: private TEST_ENV = ISATEST_DIR="$(abspath $(ISATEST_DIR))"
test-core-dynamic test-core-static: private UTB := test/core/SmokeMain.utb
test-core-dynamic: private TEST_ENV := STATIC_PREDICTION=0
test-core-static: private TEST_ENV := STATIC_PREDICTION=1
test-core-static: private TOP := -t src/core/CoreStatic.vul
test-illegal: private UTB := test/core/IllegalMain.utb
test-mdu test-rtl-mdu: private UTB := test/mdu/MDUMain.utb
test-fpu test-rtl-fpu: private UTB := test/fpu/FPUMain.utb
test-fpu test-rtl-fpu: private FP_FLAGS := -frounding-math -ffp-contract=off
test-rtl-fpu: private TEST_ENV = CXXFLAGS="$(CXXFLAGS) $(FP_FLAGS)"
test-cache test-rtl-cache: private UTB := test/cache/CacheMain.utb
test-cache: test-cache-redirect
test-cache-redirect: private UTB := test/cache/RedirectMain.utb
test-coremark: private UTB := test/coremark/CoreMarkMain.utb
test-coremark: private TOP = -t "$(COREMARK_TOP)"
test-coremark: private SIM_DIR = build/sim/coremark$(if $(filter CoreStatic.vul,$(notdir $(COREMARK_TOP))),-static)
test-coremark: private TEST_ENV = COREMARK_BIN="$(COREMARK_BIN)"
test-coremark: private CXXFLAGS = -O3
test-coremark test-coremark-cache: private SIM_HEADER := -include test/coremark/CoreMarkHarness.hpp

$(SIM_TESTS) $(CACHE_TESTS) test-coremark: test-%:
	"$(VULTOOLS)/vulsimgen" -m "$(UTB)" $(TOP) -l "$(VULTOOLS)/vullib" -o "$(SIM_DIR)" -f
	$(CXX) $(CPPFLAGS) $(CXXFLAGS) $(FP_FLAGS) $(SIM_HEADER) -std=c++20 -I"$(SIM_DIR)" "$(SIM_DIR)/main.cpp" $(LDFLAGS) $(LDLIBS) -o "$(SIM_DIR)/test"
	$(TEST_ENV) "$(SIM_DIR)/test"

ifeq ($(COREMARK_BIN),$(CURDIR)/coremark/build/coremark.bin)
test-coremark test-coremark-cache: coremark-bin
endif

test-coremark-cache: private CXXFLAGS = -O3
test-coremark-cache:
	$(PYTHON) test/coremark/cache_config.py stage test/coremark/CacheMain.utb "$(CACHE_RUN_DIR)/CacheMain.utb" $(CACHE_ARGS)
	"$(VULTOOLS)/vulsimgen" -m "$(CACHE_RUN_DIR)/CacheMain.utb" -t src/cache/CachedCore.vul -p src -l "$(VULTOOLS)/vullib" -o "$(CACHE_RUN_DIR)/sim" -f
	$(CXX) $(CPPFLAGS) $(CXXFLAGS) $(SIM_HEADER) -std=c++20 -I"$(CACHE_RUN_DIR)/sim" "$(CACHE_RUN_DIR)/sim/main.cpp" $(LDFLAGS) $(LDLIBS) -o "$(CACHE_RUN_DIR)/sim/test"
	COREMARK_BIN="$(COREMARK_BIN)" "$(CACHE_RUN_DIR)/sim/test"

coremark-cache-sweep:
	+$(PYTHON) test/coremark/cache_config.py sweep "$(MAKE)"

perf:
	+$(PYTHON) test/coremark/cache_config.py perf "$(MAKE)"

coremark-bin:
	$(MAKE) -C coremark

test-rtl: $(RTL_TESTS)

$(RTL_TESTS): test-rtl-%:
	"$(VULTOOLS)/vulrtlgen" -m "$(UTB)" -l "$(VULTOOLS)/vullib" -o "build/rtl-$*" -j "$(RTL_JOBS)" -f
	MAKEFLAGS= $(TEST_ENV) bash "build/rtl-$*/run.sh"

rtl:
	"$(VULTOOLS)/vulrtlgen" -t src/core/Core.vul -p src -l "$(VULTOOLS)/vullib" -o "$(RTL_DIR)" -j "$(RTL_JOBS)" -f

lint: rtl
	$(VERILATOR) --lint-only -Wno-fatal --Mdir "$(RTL_DIR)/obj_dir" --top-module Core_top $$(find "$(RTL_DIR)" -name '*.sv' -type f | sort)
