# Both targets run one physical cluster clock per step on one host thread.
RC := build/ref/cache
RC_DEPS := refrtl/ref.mk refrtl/cache/cache.mk refrtl/cache/ClusterBus.hpp
RC_PORTS := refrtl/Ports.hpp refrtl/cache/CachePorts.hpp
RC_CACHE := refrtl/cache/SharedL2.sv refrtl/cache/CoherentCache.sv
RC_CLUSTER := $(REF_SV) $(RC_CACHE) refrtl/cache/InOrderCluster.sv
RC_VUL := src/header.uh $(wildcard src/common/*.vul src/inorder/*.vul src/cache/*.vul)
RC_GEN := $(VULTOOLS)/vulsimgen $(wildcard $(VULTOOLS)/vullib/*)
RC_HARTS := 2 4
RC_SIM := $(foreach n,$(RC_HARTS),$(RC)/sim$(n)/test)
RC_SV := $(foreach n,$(RC_HARTS),$(RC)/sv$(n)/VInOrderCluster)
RC_FLAGS = $(REF_FLAGS) -DREF_HARTS=$*

.PHONY: ref-cache-build ref-cache-sv ref-cache-check ref-cache-speed
ref-cache-build: $(RC_SIM) $(RC_SV)
ref-cache-sv: $(RC_SV)

$(RC_SIM): $(RC)/sim%/test: $(RC_VUL) $(RC_GEN) $(RC_DEPS) refrtl/cache/Cluster.utb
	mkdir -p "$(RC)"
	sed -e 's/PARAMETER(HARTS, 2)/PARAMETER(HARTS, $*)/' -e 's/dims=\[2\]/dims=[$*]/g' refrtl/cache/Cluster.utb > "$(RC)/Cluster$*.utb"
	"$(VULTOOLS)/vulsimgen" -m "$(RC)/Cluster$*.utb" -t src/cache/InOrderCluster.vul -p src -l "$(VULTOOLS)/vullib" -o "$(@D)" -f
	$(REF_CXX) $(RC_FLAGS) -include "$(CURDIR)/refrtl/cache/ClusterBus.hpp" -I"$(@D)" "$(@D)/main.cpp" -o "$@"

$(RC_SV): $(RC)/sv%/VInOrderCluster: $(RC_CLUSTER) $(RC_PORTS) $(RC_DEPS) refrtl/cache/cluster.cpp
	mkdir -p "$(@D)"
	$(VERILATOR) -O3 --cc --exe --threads 1 --top-module InOrderCluster -GHARTS=$* \
	    --Mdir "$(@D)" -CFLAGS "$(RC_FLAGS)" $(RC_CLUSTER) "$(CURDIR)/refrtl/cache/cluster.cpp"
	+MAKEFLAGS= $(MAKE) -C "$(@D)" -f VInOrderCluster.mk -j "$(RTL_JOBS)" \
	    CXX="$(REF_CXX)" OPT_FAST=-O3 OPT_SLOW=-O3 OPT_GLOBAL=-O3

ref-cache-check: ref-cache-build
	$(PYTHON) refrtl/cache/compare.py check --cross "$(OOO_CROSS)" $(REF_ARGS)

ref-cache-speed: ref-cache-build
	$(PYTHON) refrtl/cache/compare.py speed --cross "$(OOO_CROSS)" $(REF_ARGS)

.PHONY: ref-cache-unit
ref-cache-check: ref-cache-unit
ref-cache-unit: $(RC)/unit-sim/test $(RC)/unit-sv/VCoherentCache
	$(PYTHON) refrtl/cache/compare.py unit

$(RC)/unit-sim/test: $(RC_VUL) $(RC_GEN) $(RC_DEPS) refrtl/cache/CacheUnit.hpp refrtl/cache/Cache.utb
	"$(VULTOOLS)/vulsimgen" -m refrtl/cache/Cache.utb -l "$(VULTOOLS)/vullib" -o "$(@D)" -f
	$(REF_CXX) $(REF_FLAGS) -include "$(CURDIR)/refrtl/cache/CacheUnit.hpp" -I"$(@D)" "$(@D)/main.cpp" -o "$@"

$(RC)/unit-sv/VCoherentCache: refrtl/CoreTypes.sv refrtl/CoreOps.sv $(RC_CACHE) $(RC_PORTS) $(RC_DEPS) refrtl/cache/CacheUnit.hpp refrtl/cache/cache.cpp
	mkdir -p "$(@D)"
	$(VERILATOR) -O3 --cc --exe --threads 1 --top-module CoherentCache \
	    --Mdir "$(@D)" -CFLAGS "$(REF_FLAGS)" refrtl/CoreTypes.sv refrtl/CoreOps.sv $(RC_CACHE) "$(CURDIR)/refrtl/cache/cache.cpp"
	+MAKEFLAGS= $(MAKE) -C "$(@D)" -f VCoherentCache.mk -j "$(RTL_JOBS)" \
	    CXX="$(REF_CXX)" OPT_FAST=-O3 OPT_SLOW=-O3 OPT_GLOBAL=-O3
