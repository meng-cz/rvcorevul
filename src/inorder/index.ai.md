# RV64GC 五级顺序核代码索引

[CorePipeline](CorePipeline.vul) 保存流水级寄存器、整数与浮点寄存器、CSR 和计数器。复位进入 M 模式，默认 PC 为零，浮点状态 FS 为 Initial。运行入口见[顺序核测试说明](../../test/inorder/README.md)。

## 顶层与接口

- [Core](Core.vul) 把流水线的 `iaccess` 和 `daccess` 适配到同拍返回的 `ifetch` 和带握手的 `dmem`。[CoreStatic](CoreStatic.vul) 和 [CoreDynamic](CoreDynamic.vul) 分别选择静态和动态预测。
- [CachedCore](cache/CachedCore.vul) 将同一流水线接入 [CacheHierarchy](cache/CacheHierarchy.vul)。[L1I](cache/L1I.vul) 在存储完成时使对应取指行失效，并在回填时检查 [L1D](cache/L1D.vul) 的最新副本。遍历页表时先查 L1D，再查 [L2](cache/L2.vul)，均未命中才访问外部 PTE 端口。
- 所有顶层都需要 `interrupts`、`ipte`、`dpte`。中断电平采用 mip 位号，页表端口同拍返回自然对齐的 64 位物理内存数据。使用 Bare 且关闭中断时可以把三个返回值接零。`privilege()` 返回 `CoreCsrs`，同步陷阱使 `status().error_pending` 有效一拍。核心继续在陷阱向量执行。
- `RAM_BYTES` 默认 128 KiB。物理 RAM 从零起始，另有一个默认在 `0x10000000` 的 8 字节设备窗口。无缓存顶层通过 `IO_BASE` 指定设备地址，带缓存顶层使用 `MMIO_ADDR`。

## 流水级与共享模块

1. IF 用指令侧 [PageWalker](../common/PageWalker.vul) 翻译半字对齐的 PC。物理取指接口仍按 4 字节对齐。若 32 位指令从高半字开始，先保存低 16 位，再翻译和读取下一半。第二次访问故障时，xepc 指向原指令，xtval 指向 PC+2。重定向清空暂存的半字。
2. ID 用 [header.uh](../header.uh) 的 `expand_c` 和 `core_decode` 处理 RV64GC，同时保留指令原码。检查整数与浮点加载依赖，LR、SC 和 AMO 的目的寄存器也需要等待访存结果。
3. EX 计算地址和跳转目标，按原指令长度生成链接地址，训练[分支预测器](BranchPredictor.vul)。[MDU](../common/MDU.vul) 和 [FPU](../common/FPU.vul) 分别实例化。顺序核一次等待一条长延迟指令，冲刷后丢弃未完成指令的返回值。
4. MEM 用数据侧 PageWalker 检查访问权限。发起阻塞访问后保持物理地址，AMO 的读与写之间禁止插入中断。LR/SC 按物理地址和宽度检查保留。该模型假设单核独占内存。
5. WB 写回上一条不可撤销的结果。MEM 到 WB 的边界调用 [Privilege](../common/Privilege.vul) 处理 CSR、异常、中断和返回。重定向优先于年轻指令发射，异常指令不写回。两颗核心的特权指令与分页策略见[特权模式说明](../../test/ooo/privilege.md)。
