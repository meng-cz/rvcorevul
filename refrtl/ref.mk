# Included from the rvcorevul Makefile. SV builds independently of VULCPP.
REF_DIR := build/ref
REF_SV := $(addprefix refrtl/,CoreTypes.sv CoreOps.sv Privilege.sv FpOps.sv PageWalker.sv Predictor.sv MulDiv.sv Fpu.sv Core.sv)
REF_BUS := refrtl/Bus.hpp test/CoreHarness.hpp test/CoreMarkHarness.hpp
REF_SIM := $(REF_DIR)/sim/test
REF_VER := $(REF_DIR)/sv/VCore
REF_FLAGS := -std=c++20 -O3 -march=native -DNDEBUG
REF_CXX ?= clang++
REF_ARGS ?=

.PHONY: ref-build ref-sv ref-check ref-speed
ref-build: $(REF_SIM) $(REF_VER)
ref-sv: $(REF_VER)

$(REF_SIM): refrtl/Main.utb $(REF_BUS) src/header.uh $(wildcard src/inorder/*.vul src/common/*.vul) refrtl/ref.mk $(VULTOOLS)/vulsimgen $(wildcard $(VULTOOLS)/vullib/*)
	"$(VULTOOLS)/vulsimgen" -m refrtl/Main.utb -l "$(VULTOOLS)/vullib" -o "$(@D)" -f
	$(REF_CXX) $(REF_FLAGS) -include "$(CURDIR)/refrtl/Bus.hpp" -I"$(@D)" "$(@D)/main.cpp" -o "$@"

$(REF_VER): $(REF_SV) $(REF_BUS) refrtl/main.cpp refrtl/Ports.hpp refrtl/ref.mk
	mkdir -p "$(@D)"
	$(VERILATOR) -O3 --cc --exe --threads 1 --top-module Core \
	    --Mdir "$(@D)" -CFLAGS "$(REF_FLAGS)" $(REF_SV) "$(CURDIR)/refrtl/main.cpp"
	+MAKEFLAGS= $(MAKE) -C "$(@D)" -f VCore.mk -j "$(RTL_JOBS)" \
	    CXX="$(REF_CXX)" OPT_FAST=-O3 OPT_SLOW=-O3 OPT_GLOBAL=-O3

ref-check: ref-build coremark-bin
	$(PYTHON) refrtl/check.py --cross "$(OOO_CROSS)"

ref-speed: ref-build coremark-bin
	$(PYTHON) refrtl/speed.py --cross "$(OOO_CROSS)" $(REF_ARGS)
