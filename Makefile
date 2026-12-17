VULTOOLS ?= $(if $(wildcard vultools/vulsimgen),vultools,../build)
VERILATOR ?= verilator
RTL_JOBS ?= 2
CXXFLAGS ?= -O2
ISATEST_DIR ?= $(CURDIR)/isatest
COREMARK_BIN ?= $(CURDIR)/coremark/build/coremark.bin
COREMARK_TOP ?= src/inorder/CoreDynamic.vul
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
RTL_TESTS := test-rtl-predictor test-rtl-mdu test-rtl-fpu test-rtl-cache test-rtl-cache-redirect test-rtl-isa
OOO_UNITS := decode fetch bpu rename issue muldiv execute lsu memory walker privilege retire backend core \
             fpu arith divsqrt
OOO_UNIT_TESTS := $(addprefix test-ooo-,$(OOO_UNITS))
OOO_UNIT_RTL_TESTS := $(addprefix test-rtl-ooo-,$(OOO_UNITS))
SIM_DIR = build/sim/$*
RTL_DIR := build/rtl

.PHONY: test test-rtl $(RTL_TESTS) perf $(SIM_TESTS) $(CACHE_TESTS) test-coremark test-coremark-cache coremark-cache-sweep coremark-bin rtl lint

test: $(SIM_TESTS) test-cache

test-predictor test-rtl-predictor: private UTB := test/inorder/PredictorMain.utb
test-isa test-rtl-isa: private UTB := test/inorder/ISAMain.utb
test-isa test-rtl-isa: private TEST_ENV = ISATEST_DIR="$(abspath $(ISATEST_DIR))"
test-core-dynamic test-core-static: private UTB := test/inorder/SmokeMain.utb
test-core-dynamic: private TEST_ENV := STATIC_PREDICTION=0
test-core-static: private TEST_ENV := STATIC_PREDICTION=1
test-core-static: private TOP := -t src/inorder/CoreStatic.vul
test-illegal: private UTB := test/inorder/IllegalMain.utb
test-mdu test-rtl-mdu: private UTB := test/inorder/MDUMain.utb
test-fpu test-rtl-fpu test-ooo-fpu test-rtl-ooo-fpu: private UTB := test/fpu/FPUMain.utb
test-fpu test-rtl-fpu test-ooo-fpu test-rtl-ooo-fpu: private FP_FLAGS := -frounding-math -ffp-contract=off
test-rtl-fpu test-rtl-ooo-fpu: private TEST_ENV = CXXFLAGS="$(CXXFLAGS) $(FP_FLAGS)"
test-cache test-rtl-cache: private UTB := test/inorder/cache/CacheMain.utb
test-cache: test-cache-redirect
test-cache-redirect test-rtl-cache-redirect: private UTB := test/inorder/cache/RedirectMain.utb
test-coremark perf-ooo: private UTB := test/inorder/coremark/CoreMarkMain.utb
test-coremark: private TOP = -t "$(COREMARK_TOP)"
test-coremark: private SIM_DIR = build/sim/coremark$(if $(filter CoreStatic.vul,$(notdir $(COREMARK_TOP))),-static)
test-coremark: private TEST_ENV = COREMARK_BIN="$(COREMARK_BIN)"
test-coremark perf-ooo ooo-sim: private CXXFLAGS = -O3
test-coremark test-coremark-cache perf-ooo: private SIM_HEADER := -include test/CoreMarkHarness.hpp

define compile-sim
	"$(VULTOOLS)/vulsimgen" -m "$(UTB)" $(TOP) -l "$(VULTOOLS)/vullib" -o "$(SIM_DIR)" -f
	$(CXX) $(CPPFLAGS) $(CXXFLAGS) $(FP_FLAGS) $(SIM_HEADER) -std=c++20 -I"$(SIM_DIR)" "$(SIM_DIR)/main.cpp" $(LDFLAGS) $(LDLIBS) -o "$(SIM_DIR)/test"
endef

$(SIM_TESTS) $(CACHE_TESTS) $(OOO_UNIT_TESTS) test-coremark: test-%:
	$(compile-sim)
	$(TEST_ENV) "$(SIM_DIR)/test"

ifeq ($(COREMARK_BIN),$(CURDIR)/coremark/build/coremark.bin)
test-coremark test-coremark-cache test-ooo-coremark test-rtl-ooo-coremark perf-ooo perf-ooo-bpu: coremark-bin
endif

test-coremark-cache: private CXXFLAGS = -O3
test-coremark-cache:
	$(PYTHON) test/inorder/coremark/cache_config.py stage test/inorder/coremark/CacheMain.utb "$(CACHE_RUN_DIR)/CacheMain.utb" $(CACHE_ARGS)
	"$(VULTOOLS)/vulsimgen" -m "$(CACHE_RUN_DIR)/CacheMain.utb" -t src/inorder/cache/CachedCore.vul -p src -l "$(VULTOOLS)/vullib" -o "$(CACHE_RUN_DIR)/sim" -f
	$(CXX) $(CPPFLAGS) $(CXXFLAGS) $(SIM_HEADER) -std=c++20 -I"$(CACHE_RUN_DIR)/sim" "$(CACHE_RUN_DIR)/sim/main.cpp" $(LDFLAGS) $(LDLIBS) -o "$(CACHE_RUN_DIR)/sim/test"
	COREMARK_BIN="$(COREMARK_BIN)" "$(CACHE_RUN_DIR)/sim/test"

coremark-cache-sweep:
	+$(PYTHON) test/inorder/coremark/cache_config.py sweep "$(MAKE)"

perf:
	+$(PYTHON) test/inorder/coremark/cache_config.py perf "$(MAKE)"

coremark-bin:
	$(MAKE) -C coremark

test-rtl: $(RTL_TESTS)

$(RTL_TESTS) $(OOO_UNIT_RTL_TESTS): test-rtl-%:
	"$(VULTOOLS)/vulrtlgen" -m "$(UTB)" -l "$(VULTOOLS)/vullib" -o "build/rtl-$*" -j "$(RTL_JOBS)" -f
	MAKEFLAGS= $(TEST_ENV) bash "build/rtl-$*/run.sh"

rtl:
	"$(VULTOOLS)/vulrtlgen" -t src/inorder/Core.vul -p src -l "$(VULTOOLS)/vullib" -o "$(RTL_DIR)" -j "$(RTL_JOBS)" -f

lint: rtl
	$(VERILATOR) --lint-only -Wno-fatal --Mdir "$(RTL_DIR)/obj_dir" --top-module Core_top $$(find "$(RTL_DIR)" -name '*.sv' -type f | sort)

# One simulator for JSON checkpoints, bare-metal tests and both CoreMark images.
OOO_DIR := build/sim/ooo
OOO_SIM := $(OOO_DIR)/test
OOO_GC := ../build/coremark-gc/coremark.bin
OOO_CROSS := $(or $(CROSS),riscv64-unknown-elf-)

.PHONY: test-ooo test-ooo-isa test-ooo-gc test-ooo-coremark test-ooo-coremark-gc ooo-sim ooo-gc-bin
.PHONY: test-ooo-system test-rtl-ooo-system
test-ooo: test-ooo-units test-ooo-system
test-rtl-ooo: test-rtl-ooo-units test-rtl-ooo-system
test-ooo-system: test-ooo-isa test-ooo-gc test-ooo-coremark test-ooo-coremark-gc test-ooo-priv

ooo-sim: private UTB := test/ooo/Main.utb
ooo-sim: private SIM_DIR := $(OOO_DIR)
ooo-sim: private SIM_HEADER := -include test/CoreHarness.hpp
ooo-sim:
	$(compile-sim)

test-ooo-isa: ooo-sim
	$(PYTHON) test/ooo/check.py $(OOO_SIM) isa "$(ISATEST_DIR)"

test-ooo-gc: ooo-sim
	$(PYTHON) test/ooo/check.py $(OOO_SIM) gc "$(OOO_CROSS)"

test-ooo-coremark: ooo-sim
	COREMARK_BIN="$(COREMARK_BIN)" $(OOO_SIM)

ooo-gc-bin:
	$(MAKE) -C coremark -f Makefile -f ../test/ooo/coremark.mk BUILD=../build/coremark-gc ARCH="-march=rv64gc -mabi=lp64d -mno-relax" $(OOO_GC)

test-ooo-coremark-gc: ooo-sim ooo-gc-bin
	COREMARK_BIN="$(CURDIR)/coremark/$(OOO_GC)" $(OOO_SIM)

.PHONY: test-ooo-diff
test-ooo-diff: ooo-sim
	$(PYTHON) test/ooo/check.py $(OOO_SIM) diff "$(OOO_CROSS)"

.PHONY: perf-ooo
perf-ooo: private TOP := -t src/inorder/CoreDynamic.vul
perf-ooo: private SIM_DIR := build/sim/ooo-reference
perf-ooo: ooo-sim
	$(compile-sim)
	$(PYTHON) test/ooo/perf.py "$(COREMARK_BIN)" "$(SIM_DIR)/test" "$(OOO_SIM)"

# Generate standalone hardware independently of the Verilator test driver.
YOSYS ?= yosys
OOO_RTL := build/rtl-ooo
OOO_TB := build/rtl-ooo-test
OOO_VERILATED := $(OOO_TB)/obj_dir/VCoreOOO_sim_top
OOO_RTL_INPUTS := $(wildcard src/ooo/*.vul src/common/*.vul) src/header.uh \
                  $(VULTOOLS)/vulrtlgen $(wildcard $(VULTOOLS)/vullib/*)

.PHONY: rtl-ooo synth-ooo ooo-verilator test-rtl-ooo test-rtl-ooo-diff test-rtl-ooo-coremark
rtl-ooo: $(OOO_RTL)/top.sv

$(OOO_RTL)/top.sv: $(OOO_RTL_INPUTS) Makefile
	"$(VULTOOLS)/vulrtlgen" -r -t src/ooo/CoreOOO.vul -p src -l "$(VULTOOLS)/vullib" -o "$(OOO_RTL)" -j "$(RTL_JOBS)" -f

synth-ooo: rtl-ooo
	$(YOSYS) -p "read_slang --top CoreOOO_top $$(find $(OOO_RTL) -name '*.sv' | sort | xargs); hierarchy -check -top CoreOOO_top; synth -top CoreOOO_top -noabc -noshare; check -assert; stat"

ooo-verilator: $(OOO_VERILATED)

$(OOO_VERILATED): $(OOO_RTL_INPUTS) test/ooo/Main.utb test/CoreHarness.hpp test/CoreMarkHarness.hpp Makefile
	"$(VULTOOLS)/vulrtlgen" -m test/ooo/Main.utb -l "$(VULTOOLS)/vullib" -o "$(OOO_TB)" -j "$(RTL_JOBS)" -f
	cd "$(OOO_TB)" && MAKEFLAGS= $(VERILATOR) --cc --exe --build -j "$(RTL_JOBS)" --top-module CoreOOO_sim_top \
		--output-split 16000 --output-split-cfuncs 300 -CFLAGS "-std=c++20 -O3 -include $(CURDIR)/test/CoreHarness.hpp" \
		$$(find . -name '*.sv' -not -path './obj_dir/*' | sort) ./VulTestMain.cpp

test-rtl-ooo-system: ooo-verilator test-rtl-ooo-priv
	$(PYTHON) test/ooo/check.py $(OOO_VERILATED) isa "$(ISATEST_DIR)"
	$(PYTHON) test/ooo/check.py $(OOO_VERILATED) gc "$(OOO_CROSS)"

test-rtl-ooo-diff: ooo-verilator
	$(PYTHON) test/ooo/check.py $(OOO_VERILATED) diff "$(OOO_CROSS)"

test-rtl-ooo-coremark: ooo-verilator ooo-sim ooo-gc-bin
	$(PYTHON) test/ooo/perf.py --rtl "$(COREMARK_BIN)" $(OOO_SIM) $(OOO_VERILATED)
	$(PYTHON) test/ooo/perf.py --rtl "$(CURDIR)/coremark/$(OOO_GC)" $(OOO_SIM) $(OOO_VERILATED)

# Unit tests use the same simulation and RTL recipes as the in-order core.
.PHONY: $(OOO_UNIT_TESTS) $(OOO_UNIT_RTL_TESTS) test-ooo-units test-rtl-ooo-units list-ooo-units
list-ooo-units:
	@echo $(OOO_UNITS)

test-ooo-units: $(OOO_UNIT_TESTS)
test-rtl-ooo-units: $(OOO_UNIT_RTL_TESTS)

test-ooo-core test-rtl-ooo-core: private UTB := test/ooo/CoreMain.utb
test-ooo-backend test-rtl-ooo-backend: private UTB := test/ooo/BackendMain.utb
test-ooo-decode test-rtl-ooo-decode: private UTB := test/ooo/DecodeMain.utb
test-ooo-fetch test-rtl-ooo-fetch: private UTB := test/ooo/FetchMain.utb
test-ooo-muldiv test-rtl-ooo-muldiv: private UTB := test/ooo/MulDivMain.utb
test-ooo-execute test-rtl-ooo-execute: private UTB := test/ooo/ExecuteMain.utb
test-ooo-memory test-rtl-ooo-memory: private UTB := test/ooo/MemoryMain.utb
test-ooo-walker test-rtl-ooo-walker: private UTB := test/ooo/WalkerMain.utb
test-ooo-privilege test-rtl-ooo-privilege: private UTB := test/ooo/PrivilegeMain.utb
test-ooo-retire test-rtl-ooo-retire: private UTB := test/ooo/RetireMain.utb
test-ooo-arith test-rtl-ooo-arith: private UTB := test/ooo/ArithMain.utb
test-ooo-divsqrt test-rtl-ooo-divsqrt: private UTB := test/ooo/DivSqrtMain.utb
test-ooo-lsu test-rtl-ooo-lsu: private UTB := test/ooo/LSUMain.utb
test-ooo-bpu test-rtl-ooo-bpu: private UTB := test/ooo/FrontendMain.utb
test-ooo-bpu: private SIM_DIR := build/sim/ooo-frontend
test-ooo-rename test-rtl-ooo-rename: private UTB := test/ooo/RenameMain.utb
test-ooo-issue test-rtl-ooo-issue: private UTB := test/ooo/IssueMain.utb

# Build the same testbench with one frontend parameter changed at a time.
BPU_VARIANTS := baseline btb ras
BPU_BUILDS := $(addprefix ooo-bpu-,$(BPU_VARIANTS))
BPU_ROOT := build/sim/ooo-bpu
.PHONY: perf-ooo-bpu $(BPU_BUILDS)
$(BPU_BUILDS): private UTB = $(BPU_ROOT)/$*/Main.utb
$(BPU_BUILDS): private SIM_DIR = $(BPU_ROOT)/$*/sim
$(BPU_BUILDS): private TOP := -t src/ooo/CoreOOO.vul -p src
$(BPU_BUILDS): private SIM_HEADER := -include test/CoreHarness.hpp
$(BPU_BUILDS): private CXXFLAGS = -O3
$(BPU_BUILDS): ooo-bpu-%:
	mkdir -p "$(BPU_ROOT)/$*"
	sed '/^GLOBAL()/i PARAMETER(BTB_WAYS, $(if $(filter baseline,$*),1,2));\nPARAMETER(ENABLE_RAS, $(if $(filter ras,$*),1,0));\nPARAMETER(ENABLE_TAGE, 0);' test/ooo/Main.utb > "$(UTB)"
	$(compile-sim)

perf-ooo-bpu: ooo-sim ooo-gc-bin $(BPU_BUILDS)
	$(PYTHON) test/ooo/perf.py --bpu "$(COREMARK_BIN)" "$(CURDIR)/coremark/$(OOO_GC)" $(foreach v,$(BPU_VARIANTS),$(BPU_ROOT)/$(v)/sim/test) $(OOO_SIM)

# Standard privileged ISA tests share the normal full-core testbench.
.PHONY: test-ooo-priv test-rtl-ooo-priv test-ooo-priv-diff test-rtl-ooo-priv-diff

test-ooo-priv test-ooo-priv-diff: ooo-sim
	$(PYTHON) test/ooo/privileged.py $(OOO_SIM) "$(OOO_CROSS)" $(if $(filter %-diff,$@),--qemu)

test-rtl-ooo-priv test-rtl-ooo-priv-diff: ooo-verilator
	$(PYTHON) test/ooo/privileged.py $(OOO_VERILATED) "$(OOO_CROSS)" $(if $(filter %-diff,$@),--qemu)

# Full-core, instruction-by-instruction result and exception signatures.
.PHONY: test-ooo-pipeline test-rtl-ooo-pipeline
test-ooo-diff: test-ooo-pipeline
test-rtl-ooo-diff: test-rtl-ooo-pipeline
test-ooo-pipeline: ooo-sim
	$(PYTHON) test/ooo/pipeline.py $(OOO_SIM) "$(OOO_CROSS)"
test-rtl-ooo-pipeline: ooo-verilator
	$(PYTHON) test/ooo/pipeline.py $(OOO_VERILATED) "$(OOO_CROSS)"

# The blocking pipeline uses the same memory images and QEMU signatures.
IN_DIR := build/sim/inorder
IN_SIM := $(IN_DIR)/test
.PHONY: inorder-sim
inorder-sim: private UTB := test/inorder/Main.utb
inorder-sim: private SIM_DIR := $(IN_DIR)
inorder-sim: private SIM_HEADER := -include test/CoreHarness.hpp
inorder-sim:
	$(compile-sim)

IN_TB := build/rtl-inorder-test
IN_VERILATED := $(IN_TB)/obj_dir/VCorePipeline_sim_top
IN_TESTS := test-inorder-gc test-inorder-priv test-inorder-diff
IN_RTL_TESTS := $(subst test-inorder-,test-rtl-inorder-,$(IN_TESTS))
.PHONY: test-inorder test-rtl-inorder test-inorder-coremark-gc $(IN_TESTS) $(IN_RTL_TESTS)
test-inorder: test test-inorder-gc test-inorder-priv test-inorder-coremark-gc
test-rtl-inorder: test-rtl test-rtl-inorder-gc test-rtl-inorder-priv

$(IN_TESTS): test-inorder-%: inorder-sim
	$(PYTHON) test/inorder/regress.py $(IN_SIM) "$(OOO_CROSS)" $*

test-inorder-coremark-gc: ooo-gc-bin inorder-sim
	COREMARK_BIN="$(CURDIR)/coremark/$(OOO_GC)" $(IN_SIM)

$(IN_VERILATED): $(wildcard src/inorder/*.vul src/common/*.vul) src/header.uh \
                  test/inorder/Main.utb test/CoreHarness.hpp test/CoreMarkHarness.hpp Makefile \
                  $(VULTOOLS)/vulrtlgen $(wildcard $(VULTOOLS)/vullib/*)
	"$(VULTOOLS)/vulrtlgen" -m test/inorder/Main.utb -l "$(VULTOOLS)/vullib" -o "$(IN_TB)" -j "$(RTL_JOBS)" -f
	cd "$(IN_TB)" && MAKEFLAGS= $(VERILATOR) --cc --exe --build -j "$(RTL_JOBS)" --top-module CorePipeline_sim_top \
		--output-split 16000 --output-split-cfuncs 300 -CFLAGS "-std=c++20 -O3 -include $(CURDIR)/test/CoreHarness.hpp" \
		$$(find . -name '*.sv' -not -path './obj_dir/*' | sort) ./VulTestMain.cpp

$(IN_RTL_TESTS): test-rtl-inorder-%: $(IN_VERILATED)
	$(PYTHON) test/inorder/regress.py $(IN_VERILATED) "$(OOO_CROSS)" $*

# The RTL driver resolves test port dimensions from global constants only.
# Stage literal port widths matching the elaborated hart count.
COH_CONFIGS := inorder-1 inorder-2 ooo-1 ooo-2
COH_TESTS := $(addprefix test-cluster-,$(COH_CONFIGS))
COH_STRESS := test-cluster-inorder-4 test-cluster-ooo-4
COH_RTL_TESTS := $(addprefix test-rtl-cluster-,$(COH_CONFIGS))
COH_RTL_STRESS := $(subst test-cluster-,test-rtl-cluster-,$(COH_STRESS))
.PHONY: test-rtl-coherence-4 $(COH_RTL_STRESS)
test-rtl-coherence-4: $(COH_RTL_STRESS)
.PHONY: test-coherence-4 $(COH_STRESS) test-coherence test-coherence-unit test-rtl-coherence test-rtl-coherence-unit $(COH_TESTS) $(COH_RTL_TESTS)
test-coherence-4: $(COH_STRESS)
test-coherence: test-coherence-unit $(COH_TESTS)
test-rtl-coherence: test-rtl-coherence-unit $(COH_RTL_TESTS)

test-coherence-unit: private UTB := test/cache/CacheMain.utb
test-coherence-unit: private SIM_DIR := build/sim/coherence
test-coherence-unit:
	$(compile-sim)
	"$(SIM_DIR)/test"

test-rtl-coherence-unit:
	"$(VULTOOLS)/vulrtlgen" -m test/cache/CacheMain.utb -l "$(VULTOOLS)/vullib" -o build/rtl-coherence -j "$(RTL_JOBS)" -f
	MAKEFLAGS= bash build/rtl-coherence/run.sh

COH_TOP = $(if $(filter inorder-%,$*),InOrderCluster,OooCluster)
COH_N = $(lastword $(subst -, ,$*))
COH_DIR = build/cluster/$*
COH_MAIN = $(COH_DIR)/$(if $(filter test-rtl-%,$@),RTL,Sim)Main.utb
define cluster-main
	mkdir -p "$(COH_DIR)"
	sed -e 's/PARAMETER(HARTS, 2)/PARAMETER(HARTS, $(COH_N))/' -e 's/dims=\[2\]/dims=[$(COH_N)]/g' test/cache/ClusterMain.utb > "$(COH_MAIN)"
endef

$(COH_TESTS) $(COH_STRESS): test-cluster-%:
	$(cluster-main)
	"$(VULTOOLS)/vulsimgen" -m "$(COH_MAIN)" -t "src/cache/$(COH_TOP).vul" -p src -l "$(VULTOOLS)/vullib" -o "$(COH_DIR)/sim" -f
	$(CXX) $(CPPFLAGS) $(CXXFLAGS) -std=c++20 -include chrono -I"$(COH_DIR)/sim" "$(COH_DIR)/sim/main.cpp" $(LDFLAGS) $(LDLIBS) -o "$(COH_DIR)/sim/test"
	$(PYTHON) test/cache/regress.py "$(COH_DIR)/sim/test" "$(OOO_CROSS)" $(COH_N)

$(COH_RTL_TESTS) $(COH_RTL_STRESS): test-rtl-cluster-%:
	$(cluster-main)
	"$(VULTOOLS)/vulrtlgen" -m "$(COH_MAIN)" -t "src/cache/$(COH_TOP).vul" -p src -l "$(VULTOOLS)/vullib" -o "$(COH_DIR)/rtl" -j "$(RTL_JOBS)" -f
	cd "$(COH_DIR)/rtl" && MAKEFLAGS= $(VERILATOR) --cc --exe --build -j "$(RTL_JOBS)" --top-module $(COH_TOP)_sim_top \
		--output-split 16000 --output-split-cfuncs 300 -CFLAGS "-std=c++20 -O2 -include chrono" \
		$$(find . -name '*.sv' -not -path './obj_dir/*' | sort) ./VulTestMain.cpp
	$(PYTHON) test/cache/regress.py "$(COH_DIR)/rtl/obj_dir/V$(COH_TOP)_sim_top" "$(OOO_CROSS)" $(COH_N)

include test/bench/bench.mk

include refrtl/ref.mk
include refrtl/cache/cache.mk
