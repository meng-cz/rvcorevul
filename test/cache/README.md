# 一致性 Cache 回归

在 rvcorevul 目录执行。工具位置沿用项目的 `VULTOOLS`，集成测试使用 Python 3 和 `riscv64-unknown-elf-` 工具链。可用 `CROSS` 修改编译器前缀。

| 目标 | 验证范围 |
|---|---|
| `make test-coherence-unit` | Cache 单测，无需 RISC-V 编译器 |
| `make test-coherence` | 单测及顺序、乱序两种集群的单核和双核 C++ 模型 |
| `make test-coherence-4` | 两种集群的四核 C++ 模型，包括 IRIW |
| `make test-rtl-coherence` | Cache 单测及两种集群的单核和双核 Verilator 模型 |
| `make test-rtl-coherence-4` | 两种集群的四核 Verilator 模型，包括 IRIW |
| `make test-cluster-inorder-2`、`make test-cluster-ooo-2` | 分别运行一种双核配置。后缀可换 1 或 4，使用 `test-rtl-cluster-` 前缀运行 RTL |

[CacheMain.utb](CacheMain.utb) 直接调用两个 L1I 和两个 L1D。覆盖两级命中、L2 替换后保留的 L1 副本、同一行的字节合并、取指失效、LR/SC 成败、九种 AMO 的 W/D 形式、设备访问，以及 64 轮四端口同时请求。并发 AMO 每轮须返回相邻且不同的两个旧值。

单测还使用固定随机种子产生 4096 次不同宽度的写入和原子加法。每次写入前后都用另一核的 L1I、L1D 读取目标行，与独立的字节数组比较，最后核对后备 RAM。

[ClusterMain.utb](ClusterMain.utb) 提供同一物理内存、页表读端口和设备模型。协议见[硬件索引](../../index.ai.md#多核一致性缓存)。[regress.py](regress.py) 构建[裸机程序](cluster.S)，逐 hart 检查模式、页表根、完成码、内存和统计。单核运行 M、S、U。双核运行 M/M、S/S、U/U、S/U。四核运行全 M、全 S、全 U 和 S/U/U/U。每次都从 M 模式启动，分页时分别经 MRET 和 SRET 进入目标模式。每个 hart 使用独立的 Sv39 页表，hart 0 和其他 hart 用不同虚拟地址映射同一物理数据页。

- 用 AMO 取票、LR/SC 递增和自旋锁保护普通读改写，分别检查返回值之和、最终计数和 SC 重试数。双核还强制另一个 hart 写回相同数据，确认原保留失效。
- 每个 hart 通过译码和写回路径执行全部 18 种 AMO，检查返回旧值、更新后的值和符号扩展，并验证修改高 32 位时低 32 位保持不变。
- 在同一行修改相邻字，并反复交替访问相距 2048 字节的同组行。先执行跨行指令，再由 hart 0 修改高半字，其他 hart 收到消息后执行 FENCE.I 并检查新代码。
- [order.S](order.S) 使用 16 组独立地址。双核检查带全屏障的 Store Buffering、带数据依赖的 Load Buffering 和 release/acquire 消息传递。四核检查两个有读屏障的观察者不能以相反顺序各自只看到一个写入。
- 另用四个故障镜像检查设备上的 LR、SC、AMO 和只读页上的 AMO。核对 mcause、mepc、mtval 和设备访问次数。

构建完成后可以直接增加竞争轮数。例如以下命令将每 hart 默认的 32 轮增至 512 轮。

```sh
python3 test/cache/regress.py build/cluster/ooo-4/sim/test riscv64-unknown-elf- 4 --rounds 512
```

两种模型都构建完成后，可用 `--compare` 对同一配置的每个正常和异常镜像逐字节比较 128 KiB RAM。

```sh
python3 test/cache/regress.py build/cluster/ooo-2/sim/test riscv64-unknown-elf- 2 \
    --compare build/cluster/ooo-2/rtl/obj_dir/VOooCluster_sim_top
```

这些定向测试检查具体执行结果及协议约束，不能穷举所有 RVWMO 执行或替代形式验证。
