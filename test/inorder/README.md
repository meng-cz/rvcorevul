# 顺序核回归

在 `rvcorevul` 下运行。构建工具位置由 `VULTOOLS` 指定。基础测试 `make test` 不依赖交叉编译器。整核汇编和 CoreMark 需要 `riscv64-unknown-elf-` 工具链，可用 `CROSS` 指定其他前缀。差分测试还需要 `qemu-riscv64` 和 `qemu-system-riscv64`。

```sh
make -j4 test-inorder
make test-inorder-diff
make -j2 test-rtl-inorder test-rtl-inorder-diff
```

| 目标 | 检查内容 |
|---|---|
| `test-inorder` | 基础 C++ 测试、GC 程序、特权程序和 RV64GC CoreMark |
| `test-rtl-inorder` | Verilator 下的 ISA、组件、带缓存启动、GC 和特权程序 |
| `test-inorder-gc` | 压缩指令、原子操作、除法边界、非法编码、精确异常、FENCE.I 后旧 BTB 命中的恢复和随机访存 |
| `test-inorder-priv` | M/S/U 权限和委托、CSR、xRET、WFI、SFENCE.VMA、Sv39/Sv48、跨页取指、中断、处理程序复用忙碌的乘除法和浮点单元、半字边界恢复 |
| `test-inorder-diff` | QEMU 整数、浮点、混合依赖程序，以及两种分页模式下的陷阱签名 |
| `test-inorder-coremark-gc` | RV64GC 镜像、CRC 和完成写入 |
| `test-cache-redirect` | 未完成取指时重定向、MMIO、脏页表项、跨缓存行取指和代码修改后的 FENCE.I |

GC、特权、差分和缓存重定向单项可以将 `test-` 换为 `test-rtl-`。例如 `make test-rtl-inorder-priv`。可用 `RTL_JOBS` 控制 RTL 生成并行度。

[Main.utb](Main.utb) 直接驱动 [CorePipeline](../../src/inorder/CorePipeline.vul)，将阻塞式数据端口映射到[公共内存模型](../CoreHarness.hpp)的一个读 ID。读请求被接受后仅等待应答，避免重复读设备。[regress.py](regress.py) 与乱序核共用[指令程序](../ooo/check.py)、[特权程序](../ooo/privileged.py)和[差分参考](../ooo/pipeline.py)。两核共用架构结果检查，各自检查对应的并发和流水线行为。中断注入时间根据该核心实际总线事件生成，因此程序运行次数可能不同。

[MDUMain.utb](MDUMain.utb) 对共享 MDU 检查边界值、随机输入和响应延迟。[乱序核乘除法单测](../ooo/MulDivMain.utb) 还检查连续发射和序号回绕。[缓存测试](cache/CacheMain.utb) 检查脏数据在两级缓存和后备内存间迁移时的可见性。[带缓存整核测试](cache/RedirectMain.utb) 用实际指令建立 Sv39 页表，MRET 到地址 62，执行跨行指令、C.ADDI 和自修改代码。
