# rvcorevul 开发指南

本仓库用 VULC++ 实现 RV64GC 五级顺序核、双发射乱序核和多核一致性缓存。命令均在本文件所在目录执行。
先读 [README.md](README.md) 了解构建和测试入口，按 [index.ai.md](index.ai.md) 查找模块、端口约定、同拍更新顺序和对应测试台。

## 定位修改

| 路径 | 职责与关联 |
|---|---|
| `src/header.uh` | 两核共用的数据类型、压缩指令展开、译码、整数和浮点辅助函数、缓存事务。修改类型时检查两核及测试台的所有调用点。 |
| `src/common/` | 两核分别实例化 MDU、FPU、PageWalker 和 Privilege。各核独立管理流水线和架构状态。 |
| `src/inorder/` | `CorePipeline.vul` 管理流水级、寄存器和 CSR。无缓存封装在 `Core.vul`，带缓存封装在 `cache/CachedCore.vul`。 |
| `src/ooo/` | `CoreOOO.vul` 连接前后端，`OooBackend.vul` 管理 ROB。发射、访存、退休和重命名分属不同模块。 |
| `src/cache/` | `InOrderCluster` 和 `OooCluster` 通过 `CoherentCache` 和 `SharedL2` 访问共享物理内存。 |
| `test/` | `.utb` 驱动模块或整核。`CoreHarness.hpp` 提供共用内存和中断模型，`CoreMarkHarness.hpp` 提供基准程序支持。 |
| `refrtl/` | 手写 SystemVerilog 顺序核及多核缓存参考实现。逐拍对照入口见 [单核说明](refrtl/README.md) 和 [多核说明](refrtl/cache/README.md)。 |

## 保持周期行为一致

- 改动 `SERVICE`、`REQUEST` 或 `QUERY` 时，沿子实例、顶层封装和测试台检查参数方向、位宽、数组维度及握手时机。新增断言时区分请求被接受、结果可用和状态提交三个时点。
- 改动长延迟单元时，同时检查顺序核的等待与冲刷、乱序核的连续发射与回绕。迟到结果按完整序号匹配 ROB 项，不能只看槽位。检查复位和重定向后的旧结果不会写回。
- 修改取指或异常路径时覆盖压缩指令、跨页半字拼接和第二次取指故障。此时 `xepc` 指向原指令，`xtval` 指向 PC+2。核对重定向能清空年轻指令和暂存半字。
- 区分 `src/inorder/cache/` 的单核写回缓存与 `src/cache/` 的多核写直达路径。集群中每个 hart 的 `l1d` 请求须保持到 `done`。检查写入引发的指令行失效、其他核的数据行失效及 LR/SC 保留清除。
- 修改集群端口时核对 `test/cache/ClusterMain.utb` 和 Makefile 的 `cluster-main`。构建时会按 hart 数替换测试台参数和端口维度。

## 工具与构建

基础仿真依赖 GNU Make、C++20 编译器和 VUL 工具链。Makefile 优先使用包含 `vulsimgen` 的本地 `vultools/`，否则使用 `../build/`。
作为主项目子模块时，从本目录构建并显式选用父仓库的生成器。

```sh
cmake -S .. -B ../build
cmake --build ../build --target vulsimgen vulrtlgen -j6
export VULTOOLS="$PWD/../build"
```

独立检出时可将 `VULTOOLS` 指向含 `vulsimgen`、`vulrtlgen`、`vullib/` 和 `config/` 的工具目录。Python 脚本使用 Python 3。RTL 仿真需 Verilator，`RTL_JOBS` 控制 RTL 生成并行度。
裸机汇编和 CoreMark 默认使用 `riscv64-unknown-elf-` 工具链，可用 `CROSS` 覆盖前缀。QEMU 差分另需 `qemu-riscv64` 和 `qemu-system-riscv64`。

## 按改动选择验证

先运行受影响的模块。以下目标无需 RISC-V 交叉编译器。

```sh
make -j4 test                         # 顺序核基础测试、ISA 向量、共用组件和单核缓存
make test-mdu test-ooo-muldiv         # 从两种核心的使用方式验证乘除单元
make test-fpu test-ooo-arith test-ooo-divsqrt
make test-cache test-coherence-unit  # 单核缓存和多核缓存单元
python3 test/ooo/regress.py --list
python3 test/ooo/regress.py -j4       # 乱序核和共用组件单测
python3 test/ooo/regress.py --backend both -j2 rename issue retire
make test-rtl-mdu test-rtl-ooo-muldiv
```

再根据涉及的路径补充整核或多核回归。共用逻辑变更应覆盖两核。

| 范围 | C++ 仿真 | Verilator |
|---|---|---|
| [顺序核](test/inorder/README.md) | `make test-inorder` | `make test-rtl-inorder` |
| [乱序核](test/ooo/README.md) | `make test-ooo` | `make test-rtl-ooo`，CoreMark 另跑 `make test-rtl-ooo-coremark` |
| [一致性缓存](test/cache/README.md) | `make test-coherence test-coherence-4` | `make test-rtl-coherence test-rtl-coherence-4` |

需要对照架构结果时用 `make test-inorder-diff` 或 `make test-ooo-diff test-ooo-priv-diff`。需要逐拍核对原生 SV 时用 `make ref-check` 或 `make ref-cache-check`。

生成器使用 `-f` 重建输出目录。修复应落在源文件或测试输入中。`build/sim/`、`build/rtl-*/`、`build/cluster/` 存放生成结果，逐模块回归日志在 `build/ooo-regression/`。报告失败时给出目标、后端及首个不一致的周期或指令。
