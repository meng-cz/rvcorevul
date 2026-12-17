# 无缓存 RV64GC 顺序核的原生 SystemVerilog 对照实现

[Core.sv](Core.sv) 对应 [CorePipeline.vul](../src/inorder/CorePipeline.vul) 的单核配置。默认从 PC 0、M 模式启动，hart ID 为 0，启用动态分支预测，物理 RAM 为 128 KiB，MMIO 地址为 `0x10000000`。指令、数据及两个页表端口直接连接外部存储。硬件由九个独立的 SV 源文件组成，可直接交给 Verilator，无需运行 `vulrtlgen`。浮点运算全部使用整数位向量。

带缓存的双核、四核系统以 `COHERENT=1` 实例化同一份核。缓存时序、逐拍检查和测速结果见[多核顺序核与两级一致性缓存](cache/README.md)。

## 复现

在 `rvcorevul` 根目录执行。单独构建原生核需要 Make、Clang 和 Verilator 5。双路径检查另需 `vulsimgen`、`vullib`、Python 3、RISC-V 裸机工具链、QEMU user 和 system 模拟器。CoreMark 逐拍检查通过 POSIX FIFO 传递数据。

```sh
make ref-sv RTL_JOBS=6
make -j2 ref-build RTL_JOBS=6
make ref-check
make ref-speed REF_ARGS="--cpu 24 --samples 7 --rounds 1024"
```

可通过 `VULTOOLS`、`REF_CXX`、`VERILATOR` 和 `CROSS` 指定工具。请按本机允许的 CPU 列表选择核号，也可省略 `--cpu`。更换编译参数时使用 `make -B ref-build`。构建产物和新测量记录在 `build/ref/`，本次测量的逐次纳秒数以及镜像、RAM 和状态摘要保存在 [samples.json](samples.json)。

## 周期边界

- `rst` 为同步高有效复位。请求和返回均为沿前组合信号，在上升沿采样。取指请求按四字节对齐，数据请求按八字节对齐，写掩码按字节生效。有效请求遇到 `done=0` 时等待。重定向可取消取指，已开始的数据事务必须排空。两个 PTE 读口在当拍返回。
- IF 用两个槽位保存返回的指令。满队列在出队当拍仍阻止取指。跨字的 32 位指令分别翻译前后两个半字。分支预测和执行级训练同时读取旧表项。
- ID 和 EX 处理 WB 旁路、负载使用互锁及长延迟运算。MEM 处理异常、CSR、LR/SC、AMO 两阶段访存和中断。WB 先提交更老的指令。新增的只读 `writeback` 查询暴露当前 MEM/WB 槽。
- 等价目标是核外接口和可观察状态的逐拍行为。原生核利用 EX 同时只持有一条长延迟指令的约束，乘除单元保持 4 拍和 13 拍的响应时间。除法分组执行恢复除法。浮点单元保留直接结果、算术、转换、迭代和打包路径的时序，用 64 位分段加法和全精度乘积实现融合运算。运算单元内部寄存器划分与 VUL 的自动流水线不同。

## 验收

[Bus.hpp](Bus.hpp) 复用 [CoreHarness.hpp](../test/CoreHarness.hpp)，在两条路径中执行相同的存储访问、重试、中断注入和停止判断。[check.py](check.py) 从复位后开始，每拍对比下列字段，结束后逐字节比较 RAM。

- 取指、数据和两个 PTE 端口的有效请求、地址，取指及数据端口的返回值、完成信号和数据写掩码。
- 取指 PC、各级有效位、乘除剩余拍数、FPU 忙状态、异常信息、退休和冲刷计数、分支预测统计。
- MEM/WB 的 PC、指令、写回使能、目的寄存器和数据，所有整数寄存器、浮点寄存器、CSR、舍入模式和浮点标志。

可用 `python3 refrtl/check.py isa gc priv diff mixed stalls coremark` 选择部分或全部套件。本次 488 次运行共 5,995,000 拍，另含 488 次复位检查，全部通过。覆盖 132 个 ISA 向量、原子与除法矩阵、重定向和异常、Sv39/Sv48、M/S/U 切换、访存及算术中的中断、QEMU 差分、两种基准和取指暂停与随机数据重试。逐拍对照覆盖运行过的输入序列，尚未做全状态形式等价证明。

## 速度

本次使用 Intel Core i9-14900K 的逻辑 CPU 24、Clang 14.0.0 和 Verilator 5.040。[ref.mk](ref.mk) 对两份主机程序使用 `-std=c++20 -O3 -march=native -DNDEBUG`。Verilator 另用 `-O3 --threads 1`，生成的 Makefile 将 `OPT_FAST`、`OPT_SLOW`、`OPT_GLOBAL` 均设为 `-O3`。裸机镜像在两条路径间共用，CoreMark 沿用项目的 RV64IM 十次迭代配置。

| 负载 | 周期数 | 退休指令 | vulsimgen 中位耗时 | SV + Verilator 中位耗时 | vulsimgen 百万拍/秒 | SV 百万拍/秒 | 吞吐量比 |
|---|---:|---:|---:|---:|---:|---:|---:|
| 混合负载 1,024 轮 | 60,024 | 24,418 | 13.366 ms | 59.562 ms | 4.491 | 1.008 | 4.456× |
| CoreMark | 5,556,592 | 3,681,166 | 1,265.921 ms | 5,072.906 ms | 4.389 | 1.095 | 4.007× |

[混合负载](../test/cache/cluster.S) 包含 AMO、LR/SC、自修改代码、FENCE.I、整数乘法和浮点乘加。[测速脚本](speed.py) 预热每条路径一次，再交替运行七次。每个样本都检查完成标志、周期数、运行报告、最终状态和完整 RAM。计时区间从复位后到仿真结束，包含每拍的外部存储、握手及停止检查，排除进程启动、编译、装载、复位、结果导出和逐拍校验。原生驱动每拍执行低电平和上升沿求值，遇到中断变化或访存响应可能改变后续请求时额外求值。吞吐量比按 SV 耗时中位数除以 vulsimgen 耗时中位数计算，仅反映本次模型和驱动的仿真速度。
