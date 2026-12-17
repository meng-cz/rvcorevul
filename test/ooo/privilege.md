# 顺序核与乱序核的特权模式和虚拟内存

[CorePipeline](../../src/inorder/CorePipeline.vul) 和 [CoreOOO](../../src/ooo/CoreOOO.vul) 都从 M 模式启动，支持 S 模式内核和 U 模式程序。每个核心的取指与数据访问分别使用一个[页表遍历器](../../src/common/PageWalker.vul)。顺序核在 MEM 与 WB 的边界使用共享的特权逻辑。乱序核的[后端](../../src/ooo/OooBackend.vul)保存 CSR 状态并仲裁中断，[退休模块](../../src/ooo/OooRetire.vul)调用 [Privilege](../../src/common/Privilege.vul) 处理特权指令与陷阱。

实现依据 RISC-V 特权架构 1.13 的[机器模式](https://docs.riscv.org/reference/isa/v20260120/priv/machine.html)和[监管模式](https://docs.riscv.org/reference/isa/v20260120/priv/supervisor.html)章节。CSR 指令的读写条件参见 [Zicsr 2.0](https://docs.riscv.org/reference/isa/v20260120/unpriv/zicsr.html)。本例的配置是单核 RV64、小端、固定 64 位 SXL 和 UXL，支持 Bare、Sv39、Sv48 和 Svade。

## 运行示例

在 `rvcorevul` 目录运行以下命令。特权程序使用 RISC-V 裸机工具链，差分测试另需 QEMU。顺序核的差分目标同时运行用户态指令对照。

```sh
make test-inorder-priv
make test-rtl-inorder-priv
make test-inorder-diff
make test-ooo-priv
make RTL_JOBS=8 test-rtl-ooo-priv
make test-ooo-priv-diff
make RTL_JOBS=8 test-rtl-ooo-priv-diff
```

[privilege.S](privilege.S) 在两种分页模式下分别执行同一套启动流程。程序从 PC 推导物理内存基址，同一份二进制可以在本核的物理地址 0 和 QEMU virt 的物理地址 `0x80000000` 启动。

1. M 模式建立页表，设置 `mtvec`、`medeleg`、`satp` 和 `mepc`。把 `mstatus.MPP` 设为 S，通过 `MRET` 进入虚拟地址 `0x400`。
2. S 模式把 `stvec` 设为 `0x600`，把 `sepc` 设为 `0x1000`。此时 `SPP=0`，执行 `SRET` 进入 U 模式。
3. U 程序写入自己的数据页，随后访问未映射页、写只读别名、读内核页、执行 `C.EBREAK`、访问特权 CSR，最后执行 `ECALL`。S 处理程序将每次的 `scause`、`sepc`、`stval` 和状态位写入 `0x2000` 开始的记录区。断点处理后从 `0x1022` 恢复，验证 `SRET` 保留 `sepc[1]`。最后一次陷阱转交 M 模式结束测试。
4. [测试脚本](privileged.py) 比较六条陷阱记录和最终数据。本核对断点记录 PC，对非法指令记录原始指令位。对照 QEMU 时允许这两种异常的 `stval` 为零。独立用例还检查缺页重试、跨页指令、地址别名、写缓冲背压、中断和错误路径冲刷。

## 特权状态与陷阱

复位时 `satp=0`，中断使能与委托寄存器为零，浮点状态 FS 为 Initial。通过 `privilege()` 可查看当前模式和 CSR 存储状态。`status` 字段保存可写状态位，执行 CSR 读指令时再合成 XLEN 与 SD 等只读字段。

| 用途 | 寄存器与指令 |
|---|---|
| 模式、权限与返回 | `mstatus`、`sstatus`、`MRET`、`SRET`。支持 MPRV、SUM、MXR、FS、TVM、TW 和 TSR |
| 陷阱处理 | `medeleg`、`mideleg`，M/S 两级的 `xtvec`、`xepc`、`xcause`、`xtval`、`xscratch`、`xie`、`xip` |
| 地址转换 | `satp` 支持 16 位 ASID 与 44 位根页号，写入不支持的 MODE 时保留整个旧值。`SFENCE.VMA` 对所有地址和 ASID 执行完整屏障 |
| 计数与浮点 | `mcycle`、`minstret` 可写。`cycle`、`time`、`instret` 只读，U 模式需同时通过 `mcounteren` 和 `scounteren` 检查。`time` 使用独立的每拍递增计数器。`fflags`、`frm`、`fcsr` 受 FS 控制 |

顺序核先写回已经通过访存级的指令，当前指令若触发异常则抑制写回并丢弃年轻指令。乱序核将同步异常保留在对应的 ROB 项中。到达队首并排空已提交的写和在途读后，才写入目标级的异常寄存器、保存中断使能和原特权级，并从陷阱向量重新取指。触发异常的指令不退休，年轻指令被清空。M 模式发生的异常不会向下委托。陷阱返回恢复权限与中断状态，并重新取指。

本核固定启用 [C 扩展](https://docs.riscv.org/reference/isa/v20240411/unpriv/c-st-ext.html)，指令按半字对齐，不会发生指令地址未对齐异常。按照[机器级规范的异常委托建议](https://docs.riscv.org/reference/isa/v20240411/priv/machine.html)，`medeleg[0]` 固定读零，整个寄存器的可写掩码为 `0xb3fe`。

`status().error_pending` 在同步异常入口置位一个周期。旧测试在这一拍取样，仍使用原来的 `error_code` 编号。软件应从 `mcause` 或 `scause` 读取标准异常原因。设置 `OOO_PRIV=1` 后，测试驱动继续运行处理程序，直到 EBREAK 陷入 M 模式。

## 地址转换与物理端口

| 模式 | 虚拟地址约束 | 可用页大小 |
|---|---|---|
| Bare | 地址直通 | 不分页 |
| Sv39 | 位 63 到 39 均等于位 38 | 4 KiB、2 MiB、1 GiB |
| Sv48 | 位 63 到 48 均等于位 47 | 4 KiB、2 MiB、1 GiB、512 GiB |

每个遍历器每拍读取一级页表。每级索引占 9 位，PTE 占 8 字节。非叶项的 U、A、D 必须清零。未实现 Svnapot、Svpbmt 等扩展，PTE 高 10 位保留。大页叶项的低位页号必须为零。权限检查区分取指、读、写和原子操作，SUM 不允许 S 模式执行 U 页上的指令，MXR 仅扩展读权限。MPRV 只影响数据访问。

本核选择 **Svade**。叶项 A 为零，或写入时 D 为零，会触发页故障。软件可以更新 PTE、执行 `SFENCE.VMA`，再用保持原 `sepc` 的 `SRET` 重试。普通访问可预先置 A，可写页还可预先置 D。遍历器不修改内存，也不缓存翻译结果。

| 接口 | 外部存储器约定 |
|---|---|
| `ipte(addr, data)`、`dpte(addr, data)` | 分别为取指和数据翻译提供物理 RAM 读端口。每次同拍返回一个自然对齐的 64 位小端 PTE。两者可同时读，与已接收的数据写保持一致 |
| 顺序核 `ifetch(addr, inst)` | 读取 4 字节对齐的物理字。32 位指令从高半字开始时，流水线分别翻译两次取指。带缓存版本的页表端口先查 L1D 和 L2 |
| 乱序核 `ifetch(addr, bytes)` | 从半字对齐的物理地址读取至多 8 字节，到当前 4 KiB 页末停止。跨页的 32 位指令分两次取，第二次故障时 `xepc` 指向指令开头，`xtval` 指向下一页首字节 |
| 顺序核 `dmem` | 阻塞式读写，对齐到 8 字节，写入带字节掩码。原子读改写期间阻止中断插入 |
| 乱序核 `dmem`、`dmem_response` | 使用[异步 LSU 的物理访存协议](README.md#端口约定)。地址翻译完成后才参与数据转发、LR/SC 保留和设备访问 |

物理 RAM 是从 0 开始的连续区域，大小为 `RAM_BYTES`，默认 128 KiB。另有 `IO_BASE` 处的 8 字节强序设备窗口，默认为 `0x10000000`。取指和页表访问只能落在 RAM。平台范围错误报告原访问类型的访问故障，页表格式或权限错误报告页故障，故障值均使用虚拟地址。

两核先检查取指异常和指令合法性，再检查数据地址的自然对齐，最后检查数据翻译和访问权限。按[机器级规范的同步异常优先级](https://docs.riscv.org/reference/isa/v20240411/priv/machine.html)，`FS=Off` 时浮点访存触发非法指令异常，`xtval` 记录原始指令位。[特权回归](privileged.py) 还让 S 模式处理程序开启浮点单元，执行 `SRET` 重试原 U 模式的 `C.FSDSP`。此时未对齐或越界的地址才触发对应的数据异常，`xepc` 仍指向原指令，`xtval` 改为故障地址。

## 中断与实现范围

`interrupts(pending)` 每拍提供电平信号，按 `mip` 位号接入 MSIP、MTIP、SEIP 和 MEIP。M 模式还可以通过 `mip` 设置 SSIP、STIP 和 SEIP 的软件位。S 模式只看到委托的中断位，可以通过 `sip` 写 SSIP。外部 SEIP 电平参与读值，CSR 置位和清位运算只修改软件位。

核心先处理目标为 M 的中断，再处理目标为 S 的中断，同级按 MEI、MSI、MTI、SEI、SSI、STI 的顺序选择。向量模式仅为中断添加原因码乘 4 的偏移。已接收的设备读和原子读改写完成后才进入中断。允许执行的 WFI 采用立即完成的实现。测试驱动可用 `OOO_IRQ` 指定电平掩码，`OOO_IRQ_BEGIN` 和 `OOO_IRQ_END` 指定起止周期，区间左闭右开。

`MRET`、`SRET` 和状态寄存器写入清空流水线后，两颗核心都立即重新检查中断。顺序核依次从 MEM、EX、ID 或取指 PC 选择恢复地址。乱序核依次从 ROB 队首、取指队列首包或当前取指 PC 选择恢复地址。跨页指令只取到低半字时仍保存指令起始地址。测试在这些阶段分别注入单周期 SEIP，检查返回地址、原特权级和中断使能位。顺序核还在 DIV 和 FDIV 执行期间注入 MSIP，处理程序再次使用相同单元，验证旧结果和异常标志不会写回。

[多核测试](../cache/README.md) 单独验证私有页表、共享物理页及跨核原子操作。这里的单核环境未建模 PMP 区域、TLB、硬件 A/D 更新、虚拟化、平台中断控制器和内存映射定时器。没有外部总线错误返回或多核页表一致性协议。测试覆盖本例实现的特权与分页行为，未进行完整操作系统启动或架构合规认证。
