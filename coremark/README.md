# RV64IM 裸机 CoreMark

本目录保留 EEMBC CoreMark 的五个 C 源文件、`coremark.h` 和构建本镜像所需的 RV64IM 裸机移植文件。CoreMark 源文件沿用原版权头，许可声明完整保留。 [LICENSE.md](LICENSE.md)

在仓库根目录运行 `make test-coremark`。该命令使用 `riscv64-unknown-elf-` 工具链构建平坦镜像，用 Python 3 检查 ELF 指令集，再用新版 VUL 生成和运行仿真器。切换工具链时使用 `-B` 重建镜像，例如 `make -B test-coremark CROSS=riscv64-linux-gnu-`。

```sh
make coremark-bin
make test-coremark
make test-inorder-coremark-gc
make test-coremark COREMARK_TOP=src/inorder/CoreStatic.vul
make test-coremark COREMARK_BIN=/path/to/coremark.bin
make perf
```

镜像位于 `coremark/build/coremark.bin`，动态和静态预测仿真器分别位于 `build/sim/coremark/test` 和 `build/sim/coremark-static/test`。仿真默认使用动态分支预测并以 `-O3` 构建，可通过命令行的 `CXXFLAGS` 覆盖。直接运行仿真器时，通过 `COREMARK_BIN` 指定平坦镜像。传入自备镜像时可复用相同的加载和完成协议。

默认镜像使用 2,000 字节静态工作区、performance seeds 和 10 轮迭代，入口地址为 0。驱动将镜像加载到 128 KiB 指令和数据空间，在收到对 `0x10000000` 的完整 64 位完成码写入后输出 `COREMARK_SIM_RESULT`，包含模拟周期、退休数、CPI、分支预测统计和宿主仿真吞吐量。镜像使用合成计时器，不能据此报告官方 CoreMark/MHz 分数。

## 分支预测对比

`make perf` 在无缓存顶层分别运行动态、静态预测，再运行下文的四组缓存配置。脚本以无缓存动态预测为基准，核对各组的完成码和退休指令数，并检查分支预测及缓存参数变化对统计量的影响。`make coremark-cache-sweep` 只运行基准和四组缓存配置。

默认镜像的两组无缓存仿真均退休 3,681,166 条指令，记录 697,943 次分支预测。

| 预测方式 | 模拟周期 | CPI | BTB 命中 | 误预测 | 预测准确率 |
|---|---:|---:|---:|---:|---:|
| 静态，始终预测顺序执行 | 5,091,554 | 1.383136 | 0 | 417,914 | 40.12% |
| 动态，64 项 BTB | 4,456,162 | 1.210530 | 659,610 | 100,218 | 85.64% |

## 两级缓存仿真

```sh
make test-cache
make test-coremark-cache
make test-coremark-cache L1I_SETS=4 L1D_SETS=4 L2_SETS=16 L2_MEM_BEAT_BYTES=8
make coremark-cache-sweep
```

带缓存的顶层连接只读 L1I、写回并写缺失分配的 L1D 和 L2，以及对主存时序建模的 Mem。所有行均为 64 B，L1 四路，L2 八路，组内优先填空路，组满后按路轮转替换。L2 分别接收 I 和 D 请求，轮转调度并串行处理整行事务。L1D 存储完成时使同地址的 L1I 行失效。回填取指行时检查 L1D 中的最新数据。MMIO 完成访问绕过缓存，周期在收到完成码时结算，尚驻留在缓存中的脏行可随之后的正常驱逐写回。

| 参数 | 默认值 | 含义 |
|---|---:|---|
| `L1I_SETS` / `L1D_SETS` / `L2_SETS` | 32 / 16 / 64 | 组数，取正的 2 次幂 |
| `L1_L2_BEAT_BYTES` / `L2_MEM_BEAT_BYTES` | 16 / 16 | 两段链路的每拍字节数，可取 8、16、32 或 64 |
| `L1_LOOKUP_CYCLES` / `L2_LOOKUP_CYCLES` | 1 / 4 | 接收并开始处理请求后的查找周期 |
| `REQUEST_CYCLES` / `REFILL_CYCLES` | 1 / 1 | 向下一级首发请求的延迟，以及接收最后一拍后的回填或提交延迟 |
| `MEM_ACCESS_CYCLES` | 20 | Mem 接收请求后到允许数据传输的访问周期 |

延迟参数取正整数。缓存层间一次成功握手传一拍数据。仲裁、响应和背压按实际发生的周期计入。Mem 的后备读写端口每次访问一行，镜像和数据由仿真驱动持有。每组配置使用独立的 `build/sim/coremark-cache/` 子目录。输出中的 `CACHE_STATS` 记录各级命中、缺失、回填、写回及收发拍数，`CACHE_MEM` 单列 Mem 读写和传输拍数。

以下为默认 10 轮镜像的实测结果。各组均退休 3,681,166 条指令并收到相同完成码。无缓存基线的内存服务始终就绪，表中周期反映缓存模型加入的等待及不同参数的影响。

| 配置 | 模拟周期 | L1I 缺失 | L1D 缺失 | L2 缺失 | Mem 读拍数 |
|---|---:|---:|---:|---:|---:|
| 无缓存 | 4,456,162 | — | — | — | — |
| 默认缓存 | 12,844,298 | 126 | 49 | 174 | 696 |
| 小容量 4 / 4 / 16 组 | 12,986,939 | 8,428 | 1,963 | 638 | 2,376 |
| 窄链路 8 / 8 B/拍 | 12,845,694 | 126 | 49 | 174 | 1,392 |
| Mem 访问 40 拍 | 12,847,778 | 126 | 49 | 174 | 696 |
