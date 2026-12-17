# 四种设计的仿真吞吐量

在 rvcorevul 根目录运行下列命令。需要 VULCPP 工具、Clang、Verilator、Python 3 和 RISC-V 裸机工具链。可用 `VULTOOLS` 选择生成器目录，用 `CROSS` 选择交叉编译器前缀。

```sh
make -j2 bench-build RTL_JOBS=3
make bench-speed
```

默认各运行 256 轮，每条路径先运行一次预热，再交替执行五次。Linux 上可用 `make bench-speed BENCH_ARGS="--cpu 24 --samples 5 --rounds 256"` 将两条路径固定到同一逻辑 CPU。请选当前进程可用的 CPU。只测一个目标可加 `--config ooo-2`。更换编译器或编译参数时用 `make -B bench-build` 强制重建。

## 构建和计时

[bench.mk](bench.mk) 为每个目标使用同一份 VUL 设计及相同的 UTB。两条路径的 C++ 编译都用 `-std=c++20 -O3 -march=native -DNDEBUG`。Verilator 另启用自身的 `-O3` 优化，指定 `--threads 1`，并将生成的 Makefile 的 `OPT_FAST`、`OPT_SLOW` 和 `OPT_GLOBAL` 都设为 `-O3`。`RTL_JOBS` 控制构建并行度。仿真不开波形追踪。

| 目标 | 顶层和端口 | 测试驱动 |
|---|---|---|
| `inorder` | 无缓存 CorePipeline，阻塞访存 | [顺序核](../inorder/Main.utb) |
| `ooo` | 无缓存 CoreOOO，异步 LSU | [乱序核](../ooo/Main.utb) |
| `inorder-2` | InOrderCluster，双核私有 L1I/D、共享 L2 | [集群](../cache/ClusterMain.utb) |
| `ooo-2` | OooCluster，双核私有 L1I/D、共享 L2 | [集群](../cache/ClusterMain.utb) |

[测速脚本](speed.py) 通过 [regress.py](../cache/regress.py) 编译 [M 模式裸机程序](../cache/cluster.S)，每种配置的两条路径共用同一个镜像。单核使用 EBREAK 停止，双核等待两个 hart 都写入完成码。负载包括 AMO、LR/SC、锁、共享行与同组冲突、跨行代码修改和 FENCE.I。双核增加内存序测试。测速版本每 16 轮执行一组整数乘法、浮点乘法和融合乘加，逐次比较两种算法的结果，并在主机复核累加值。

驱动使用 `steady_clock` 从复位完成后计至仿真循环结束。计入每拍的外部存储、握手和完成检测，排除生成、编译、进程启动、镜像装载、复位、结束后的状态读取和文件输出。每个样本均重新启动进程。双核以整个集群每秒推进的时钟数计量，每次调用 `sim_nextcycle()` 计一拍。集群日志的 `cycles` 是从零开始的末拍下标，测速输出使用实际拍数。

任何一次的完成签名、乘法校验、周期数、运行报告或 128 KiB RAM 比对失败都会中止测速。单核报告包含整数与浮点寄存器，集群报告包含各 hart 的状态和缓存计数。逐次纳秒数、镜像与 RAM 摘要及报告保存在 `build/bench/results.json`。吞吐量为周期数除以耗时中位数，倍率为 RTL 耗时中位数除以 simgen 耗时中位数。

## 实测记录

本次使用 Intel Core i9-14900K 的逻辑 CPU 24，Clang 14.0.0 和 Verilator 5.040。运行 `make VULTOOLS=../build/ooo-opt bench-speed BENCH_ARGS="--cpu 24 --rounds 256 --samples 5"`。八个可执行文件的计时均在编译和回归完成后进行。表中倍数使用未取整的时间计算。

| 设计 | 模拟周期 | simgen 中位用时 (ms) | RTL 中位用时 (ms) | simgen 千周期/秒 | RTL 千周期/秒 | simgen / RTL |
|---|---:|---:|---:|---:|---:|---:|
| 无缓存顺序单核 | 15,384 | 3.555 | 301.954 | 4,327.88 | 50.948 | 84.95× |
| 无缓存乱序单核 | 10,980 | 9.866 | 4,566.180 | 1,112.91 | 2.405 | 462.82× |
| 顺序双核 | 17,856 | 12.136 | 879.528 | 1,471.28 | 20.302 | 72.47× |
| 乱序双核 | 14,385 | 31.683 | 14,205.982 | 454.03 | 1.013 | 448.38× |

每组五个样本的最慢与最快用时之差均小于中位数的 3%。[原始记录](samples.json) 包含逐次用时及校验信息。

这些数值衡量同一设计在两条仿真路径上的速度。simgen 驱动每拍执行当前逻辑并提交状态。生成的 Verilator 驱动在时钟翻转以及处理外部服务时多次调用 `eval()`，本次计时包含这些调用。数据只适用于这套负载、驱动和构建环境，无法单独推导高层组件替换前后的提速或硬件最高频率。
