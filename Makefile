VULTOOLS ?= vultools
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

SIM_TESTS := test-isa test-core-dynamic test-core-static test-illegal test-mdu test-fpu
RTL_DIR := build/rtl

.PHONY: test $(SIM_TESTS) $(CACHE_TESTS) test-coremark test-coremark-cache coremark-cache-sweep coremark-bin rtl lint

test: $(SIM_TESTS)

test-isa: private UTB := test/isa/ISAMain.utb
test-isa: private TEST_ENV = ISATEST_DIR="$(ISATEST_DIR)"
test-core-dynamic test-core-static: private UTB := test/core/SmokeMain.utb
test-core-dynamic: private TEST_ENV := STATIC_PREDICTION=0
test-core-static: private TEST_ENV := STATIC_PREDICTION=1
test-core-static: private TOP := -t src/core/CoreStatic.vul
test-illegal: private UTB := test/core/IllegalMain.utb
test-mdu: private UTB := test/mdu/MDUMain.utb
test-fpu: private UTB := test/fpu/FPUMain.utb
test-fpu: private FP_FLAGS := -frounding-math -ffp-contract=off
test-cache: private UTB := test/cache/CacheMain.utb
test-cache: test-cache-redirect
test-cache-redirect: private UTB := test/cache/RedirectMain.utb
test-coremark: private UTB := test/coremark/CoreMarkMain.utb
test-coremark: private TOP = -t "$(COREMARK_TOP)"
test-coremark: private TEST_ENV = COREMARK_BIN="$(COREMARK_BIN)"
test-coremark: private CXXFLAGS = -O3
test-coremark test-coremark-cache: private SIM_HEADER := -include test/coremark/CoreMarkHarness.hpp

$(SIM_TESTS) $(CACHE_TESTS) test-coremark: test-%:
	"$(VULTOOLS)/vulsimgen" -m "$(UTB)" $(TOP) -l "$(VULTOOLS)/vullib" -o "build/sim/$*" -f
	$(CXX) $(CPPFLAGS) $(CXXFLAGS) $(FP_FLAGS) $(SIM_HEADER) -std=c++20 -I"build/sim/$*" "build/sim/$*/main.cpp" $(LDFLAGS) $(LDLIBS) -o "build/sim/$*/test"
	$(TEST_ENV) "build/sim/$*/test"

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

coremark-bin:
	$(MAKE) -C coremark

rtl:
	"$(VULTOOLS)/vulrtlgen" -t src/core/Core.vul -p src -l "$(VULTOOLS)/vullib" -o "$(RTL_DIR)" -j "$(RTL_JOBS)" -f

lint: rtl
	$(VERILATOR) --lint-only -Wno-fatal --Mdir "$(RTL_DIR)/obj_dir" --top-module Core_top $$(find "$(RTL_DIR)" -name '*.sv' -type f | sort)
