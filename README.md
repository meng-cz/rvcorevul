# RV64GC 五级顺序核与双发射乱序核

本项目用 VULC++ 描述顺序和乱序两颗 RISC-V 核心。两颗核心分别实例化 [src/common](src/common/) 中的独立模块，包含 [MDU](src/common/MDU.vul)、[FPU](src/common/FPU.vul)、指令和数据两路 [PageWalker](src/common/PageWalker.vul) 以及 [Privilege](src/common/Privilege.vul)。[src/header.uh](src/header.uh) 定义公共数据类型、RV64C 展开、译码和运算函数。两颗核心各自保存流水线与架构状态。

| 功能 | 设计 | 测试 | C++ 回归 | RTL 回归 |
|---|---|---|---|---|
| 五级顺序核及缓存 | [src/inorder](src/inorder/) | [test/inorder](test/inorder/README.md) | `make test-inorder` | `make test-rtl-inorder` |
| 双发射乱序核 | [src/ooo](src/ooo/) | [test/ooo](test/ooo/) | `make test-ooo` | `make test-rtl-ooo` |
| 一致性多核 Cache | [src/cache](index.ai.md#多核一致性缓存) | [test/cache](test/cache/README.md) | `make test-coherence test-coherence-4` | `make test-rtl-coherence test-rtl-coherence-4` |
| 共用浮点单元 | [FPU](src/common/FPU.vul) | [test/fpu](test/fpu/) | `make test-fpu` | `make test-rtl-fpu` |

顺序核的无缓存顶层 [Core](src/inorder/Core.vul) 可切换静态和动态分支预测，带缓存顶层 [CachedCore](src/inorder/cache/CachedCore.vul) 接入独立的 L1 指令和数据缓存、共享 L2 和主存时序模型。两种顶层都支持 16/32 位混合取指、LR/SC、AMO、M/S/U 模式与 Sv39/Sv48。新增端口和状态更新顺序见[顺序核代码索引](index.ai.md#五级顺序核)。

[RV64GC 乱序核心](src/ooo/CoreOOO.vul) 使用 16 项重排序缓冲区，支持双发射、双提交、寄存器重命名和分支推测。各级的模块入口、状态归属和同拍更新顺序见[乱序核代码索引](index.ai.md#双发射乱序核)。支持 [M、S、U 模式和 Sv39、Sv48 分页](test/ooo/privilege.md)，可用 `make test-ooo-priv` 运行专项测试。

[混合分支预测器](src/ooo/BranchFrontend.vul) 使用双路 BTB、返回地址栈和四张不同历史长度的 TAGE 表，可用 `make perf-ooo-bpu` 逐项比较预测效果。[异步 LSU](src/ooo/LSU.vul) 支持 4 笔在途读、乱序返回、逐字节转发和 4 项已提交写缓冲。

在本目录运行 `python3 test/ooo/regress.py -j 4` 可独立验证乱序核及共用组件的 17 个模块，无需交叉编译器。筛选模块、切换到 Verilator 和查看日志的方法见[逐模块回归](test/ooo/README.md#逐模块回归)。`make test-ooo` 包括模块单测、整核 ISA、特权测试和两种 CoreMark 镜像。`make perf-ooo` 与五级核心比较同一镜像的模拟周期。硬件综合和 Verilator 仿真分别使用 `make synth-ooo` 和 `make test-rtl-ooo`。

## 多核系统

[InOrderCluster](src/cache/InOrderCluster.vul) 和 [OooCluster](src/cache/OooCluster.vul) 分别实例化同构的顺序核或乱序核。每个 hart 有独立的 L1I、L1D、页表遍历器和 `mhartid`。共享 L2 使用写直达和广播失效，按物理地址统一处理 LR/SC 和 AMO。多核模式按程序顺序发送数据请求，乱序核保留计算乱序执行能力。端口、访存排序和适用范围见[一致性 Cache 索引](index.ai.md#多核一致性缓存)。

运行 `make test-coherence` 检查 Cache 单元和两种核心的单核、双核裸机程序。`make test-coherence-4` 追加四核竞争和内存序测试。`make test-rtl-coherence test-rtl-coherence-4` 在 Verilator 上运行相同的测试。详见[测试说明](test/cache/README.md)。

## 仿真速度对照

`make bench-speed` 使用相同的 C++ 编译器和 `-O3`，比较 `vulsimgen` 与 `vulrtlgen + Verilator` 的仿真吞吐量。覆盖无缓存顺序单核、无缓存乱序单核、顺序双核和乱序双核。另可用 `make bench-sim` 构建四个 simgen 目标，通过 `--baseline-dir` 对照修改前后的同一设计。构建参数、正确性检查与实测结果见[测速说明](test/bench/README.md)。

另有一份[原生 SystemVerilog 无缓存顺序核](refrtl/README.md)。`make ref-check` 将其与 `CorePipeline` 逐拍对照，`make ref-speed` 比较 `vulsimgen` 与原生 SV 经 Verilator 编译后的仿真速度。

[原生 SV 多核顺序核与两级一致性缓存](refrtl/cache/README.md) 复用同一份顺序核。`make ref-cache-check` 逐拍检查缓存端口和双核、四核系统，`make ref-cache-speed` 在相同裸机镜像上对比两条路径的吞吐量。

## 构建与仿真

作为子模块使用时，在主项目根目录构建工具，再进入本目录运行测试。

```sh
cmake -S . -B build -DCMAKE_BUILD_TYPE=Release
cmake --build build -j6
cd rvcorevul
make -j6 test
make perf
```

功能仿真需要 GNU Make 和支持 C++20 的编译器。Makefile 优先使用本地 `vultools/`，否则使用 `../build/`。可用 `make test VULTOOLS=/path/to/tools` 指定包含生成器和 `vullib/` 的目录。

| 命令 | 检查内容 |
|---|---|
| `make test` | 运行基础 C++ 测试，无需交叉工具链 |
| `make test-isa` | [132 份 RV64IMFD 指令向量](isatest/README.md)，检查退休数、整数和浮点寄存器、浮点状态及访存结果 |
| `make test-core-dynamic test-core-static test-illegal` | 两种预测模式下的流水线控制流和非法指令到达写回级时的异常信息 |
| `make test-predictor` | 同周期查询和训练、计数器饱和、同组冲突和复位 |
| `make test-mdu test-fpu` | 整数乘除法的结果、延迟和复位，以及浮点定向与差分测试 |
| `make test-cache` | 取指重定向、组内替换、仲裁、回填和写回 |

[顺序核整核回归](test/inorder/README.md) 使用 `make test-inorder`，可单独执行 `make test-inorder-gc test-inorder-priv`。`make test-inorder-diff` 使用 QEMU 对照整数、浮点和特权程序。

`make perf` 需要 Python 3 和 `riscv64-unknown-elf-` 工具链。它在六组配置上运行同一份 [CoreMark 裸机镜像](coremark/README.md)，核对完成码和退休指令数，并汇总模拟周期、CPI、分支误预测数及缓存统计。

## RTL 验证

安装 Verilator 后，可复用功能仿真的测试程序验证生成的 SystemVerilog。整核生成耗时较长，可单独运行对应组件的测试。

```sh
make test-rtl                         # 预测器、乘除法单元、浮点单元、缓存层次和整核 ISA
make test-rtl-inorder                 # 包含基础 RTL、GC 与 M/S/U 特权程序
make test-rtl-mdu                     # 单独验证乘除法单元
make lint RTL_JOBS=4                  # 生成 Core 并运行 Verilator lint
```

`RTL_JOBS` 控制生成 RTL 时并行处理的模块数。C++ 仿真产物位于 `build/sim/`，RTL 仿真产物和日志位于 `build/rtl-*/`。

## VULC++ 组件

- [分支预测器](src/inorder/BranchPredictor.vul) 用双读端口 `MAP` 实现直接映射的分支目标表。按字地址选择组并保留半字地址标签，取指和执行级读取同一周期开始时的表项，执行级对目标地址和两位饱和计数器的更新在下一周期可见。
- [L1 指令缓存](src/inorder/cache/L1I.vul) 用四路 `MAP` 保存缓存行。`KeyHash` 将行首地址换算为行号，回填时按 FIFO 替换，命中不改变顺序。L1 数据缓存和 L2 需要读取被替换的脏行并写回，因此保留显式的选路和写回逻辑。
- [乘除法单元](src/common/MDU.vul) 含独立的 3 拍乘法和 12 拍除法流水线。计入输入寄存器后，结果在发射后第 4 和第 13 个时钟沿可用。顺序核在 EX 等待返回，乱序核使用序号匹配 ROB 项。
