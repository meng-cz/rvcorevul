# RV64IMFD 五级流水线

本项目用 VULC++ 描述一颗顺序执行的 RISC-V 核心。无缓存顶层 [Core](src/core/Core.vul) 可切换静态和动态分支预测，带缓存顶层 [CachedCore](src/cache/CachedCore.vul) 接入独立的 L1 指令和数据缓存、共享 L2 和主存时序模型。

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
| `make test` | 运行下面各项 C++ 功能仿真 |
| `make test-isa` | [132 份 RV64IMFD 指令向量](isatest/README.md)，检查退休数、整数和浮点寄存器、浮点状态及访存结果 |
| `make test-core-dynamic test-core-static test-illegal` | 两种预测模式下的流水线控制流和非法指令到达写回级时的异常信息 |
| `make test-predictor` | 同周期查询和训练、计数器饱和、同组冲突和复位 |
| `make test-mdu test-fpu` | 整数乘除法的结果、延迟和复位，以及浮点定向与差分测试 |
| `make test-cache` | 取指重定向、组内替换、仲裁、回填和写回 |

`make perf` 需要 Python 3 和 `riscv64-unknown-elf-` 工具链。它在六组配置上运行同一份 [CoreMark 裸机镜像](coremark/README.md)，核对完成码和退休指令数，并汇总模拟周期、CPI、分支误预测数及缓存统计。

## RTL 验证

安装 Verilator 后，可复用功能仿真的测试程序验证生成的 SystemVerilog。整核生成耗时较长，可单独运行对应组件的测试。

```sh
make test-rtl                         # 预测器、乘除法单元、浮点单元、缓存层次和整核 ISA
make test-rtl-mdu                     # 单独验证乘除法单元
make lint RTL_JOBS=4                  # 生成 Core 并运行 Verilator lint
```

`RTL_JOBS` 控制生成 RTL 时并行处理的模块数。C++ 仿真产物位于 `build/sim/`，RTL 仿真产物和日志位于 `build/rtl-*/`。

## VULC++ 组件

- [分支预测器](src/core/BranchPredictor.vul) 用双读端口 `MAP` 实现直接映射的分支目标表。取指和执行级按指令字地址读取同一周期开始时的表项，执行级对目标地址和两位饱和计数器的更新在下一周期可见。
- [L1 指令缓存](src/cache/L1I.vul) 用四路 `MAP` 保存缓存行。`KeyHash` 将行首地址换算为行号，回填时按 FIFO 替换，命中不改变顺序。L1 数据缓存和 L2 需要读取被替换的脏行并写回，因此保留显式的选路和写回逻辑。
- [乘除法单元](src/core/MDU.vul) 用两级 `PIPELINE` 计算并对齐 16 位乘法的部分积。累加器收到有效结果后发起下一对操作，完整乘法和除法从请求到结果可用分别为 52 和 68 个周期。
