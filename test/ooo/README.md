# RV64GC 双发射乱序核心

[CoreOOO](../../src/ooo/CoreOOO.vul) 是一个单核 VULC++ 周期模型，支持 [M、S、U 模式和 Sv39、Sv48 分页](privilege.md)。它与[五级核心](../../src/inorder/CorePipeline.vul)共用整数译码、ALU、访存扩展函数和[浮点执行单元](../../src/common/FPU.vul)。两颗核心使用各自的取指、调度、分支预测和提交逻辑。

各级模块的接口、状态归属和同拍更新顺序见[乱序核代码索引](../../index.ai.md#双发射乱序核)。

## 逐模块回归

[regress.py](regress.py) 使用 [Makefile](../../Makefile) 的 `OOO_UNITS` 清单。每个测试都把被测模块单独设置为 `TOP`，从公开的服务、请求和查询端口驱动与检查。包含子模块的测试会实例化真实子模块，外部取指、数据和页表端口由测试程序响应。单元测试无需 RISC-V 工具链或 QEMU。

在 `rvcorevul` 目录运行以下命令。默认使用 C++ 仿真，省略模块名时测试全部 17 个模块。

```sh
python3 test/ooo/regress.py --list
python3 test/ooo/regress.py -j 4
python3 test/ooo/regress.py --backend rtl walker memory
python3 test/ooo/regress.py --backend both -j 3 --system --diff
```

`-j` 控制同时测试的模块数，`RTL_JOBS` 控制每次 RTL 生成时的并行度。设置 `VULTOOLS` 环境变量可选择工具目录。脚本逐项报告结果、耗时和日志路径，在 `build/ooo-regression/` 下按后端与模块保存日志。某项失败后继续运行其余项目，最后以非零状态退出。重跑同一项会覆盖对应日志。

- `--system` 追加所选后端的整核回归。两种后端都检查 ISA、乱序专项和特权程序，C++ 路径还运行两份 CoreMark。
- `--diff` 追加流水线、整数与特权差分，需要 `qemu-riscv64` 和 `qemu-system-riscv64`。这两个选项独立生效，都需要 RISC-V 裸机工具链。
- `make test-ooo-units` 和 `make test-rtl-ooo-units` 分别运行两种后端的全部单测。单项使用 `make test-ooo-模块名` 或 `make test-rtl-ooo-模块名`，例如 `make test-ooo-retire`。
- `make test-ooo-system` 和 `make test-rtl-ooo-system` 只运行整核回归。RTL 与 C++ 的 CoreMark 计数对照可单独运行 `make test-rtl-ooo-coremark`。

| 模块名 | 被测顶层和测试入口 | 主要检查 |
|---|---|---|
| `decode` | [OooDecode](DecodeMain.utb) | 混合指令长度、跨页拼接、保留编码、控制转移、LR 与 CSR |
| `fetch` | [OooFetch](FetchMain.utb) | 跨页等待与取消、访问故障、第二条指令的跳转预测和返回栈 |
| `bpu` | [BranchFrontend](FrontendMain.utb) | BTB 替换、RAS 回绕与恢复、TAGE 训练 |
| `rename` | [OooRename](RenameMain.utb) | 同包依赖、同名写、同拍提交与分配、x0、f0 和冲刷 |
| `issue` | [OooIssue](IssueMain.utb) | 序号回绕、屏障、功能单元冲突和空窗口 |
| `muldiv` | [MDU](MulDivMain.utb) | 乘积高位、除零、溢出、字运算、逐拍有效位与序号、复位 |
| `execute` | [OooExecute](ExecuteMain.utb) | 双通道结果、地址异常、FS 和舍入模式检查、乘法与浮点回写 |
| `lsu` | [LSU](LSUMain.utb) | 读 ID 乱序返回、逐字节转发、序号回绕和满队列同拍出入 |
| `memory` | [OooMemory](MemoryMain.utb) | 访存和页表遍历并发、请求重试、LR 与其他原子操作的权限 |
| `walker` | [PageWalker](WalkerMain.utb) | Sv39、Sv48 页表端口地址、取消重启、大页、SUM、MXR 和访问故障 |
| `privilege` | [Privilege](PrivilegeMain.utb) | CSR 读写、委托、中断向量、MRET 和 SRET |
| `retire` | [OooRetire](RetireMain.utb) | 双提交、年轻指令异常、浮点标志、中断优先级和串行指令 |
| `backend` | [OooBackend](BackendMain.utb) | ROB 回绕、整包分配、唤醒、重定向与迟到结果 |
| `core` | [CoreOOO](CoreMain.utb) | 复位向量、错误路径副作用、队列背压、停顿恢复与精确退休 |
| `fpu` | [FPU](../fpu/FPUMain.utb) | 复用两颗核心共享的浮点定向和差分测试 |
| `arith` | [FPUArithmetic](ArithMain.utb) | 未舍入的加减、乘法和融合运算、特殊值与响应保持 |
| `divsqrt` | [FPDivSqrt](DivSqrtMain.utb) | 64 步迭代、规格化、余数粘滞位、忙碌握手与复位 |

`privilege` 单测直接提供当前 CSR 和操作，整核的 `test-ooo-priv` 则在核心上执行特权程序。`muldiv` 从发射服务写入输入寄存器开始计时，输入在第一个时钟沿生效，再经过 3 拍乘法或 12 拍除法，在第 4 或第 13 个时钟沿后检查输出。

## 运行

先按照[仓库说明](../../README.md)构建主项目。在 `rvcorevul` 目录运行以下命令。默认使用 `../build/` 或本地的 `vultools/`，可用 `VULTOOLS` 指定工具目录。汇编和 CoreMark 测试需要 `riscv64-unknown-elf-` 工具链，可用 `CROSS` 切换前缀。

```sh
make -j4 test-ooo
make test-ooo-diff        # 另需 qemu-riscv64
make test-ooo-priv-diff   # 另需 qemu-system-riscv64
make perf-ooo
make -j4 perf-ooo-bpu
```

| 命令 | 检查内容 |
|---|---|
| `make test-ooo-isa` | 逐个加载 [isatest](../../isatest/README.md) 的 132 份 JSON，比较退休数、32 个整数寄存器、32 个浮点寄存器、fflags、frm 及完整数据区 |
| `make test-ooo-gc` | 检查混合指令长度、除法与取余、异步访存、原子操作、精确异常、FENCE.I、乱序执行与推测恢复 |
| `make test-ooo-coremark` | 运行与五级核心相同的 RV64IM 镜像，检查 MMIO 完成码、字节掩码和周期计数 |
| `make test-ooo-coremark-gc` | 单独构建 RV64GC 镜像，启用压缩指令。完成前再检查 10 轮迭代及链表、矩阵、状态机三项 CRC |
| `make test-ooo-priv` | 在 M、S、U 模式下检查 CSR、异常和中断、页表遍历与缺页恢复 |
| `make test-ooo` | 运行上述五项及全部模块单测，整核用例共用一次生成和编译 |
| `make test-ooo-priv-diff` | 用两份[特权模式启动镜像](privilege.S)与 QEMU virt 对照陷阱记录和数据 |
| `make test-ooo-diff` | 先运行流水线差分，再比较 12 个固定种子程序的 6,144 个 64 位中间结果 |
| `make test-ooo-pipeline` 和 `make test-rtl-ooo-pipeline` | 单独运行流水线差分，核对浮点结果与异常标志、混合依赖和内存写入，需要 `qemu-riscv64` |
| `make perf-ooo-bpu` | 在两份 CoreMark 镜像上比较原版直映 BTB、双路 BTB、加入 RAS 和完整混合预测四种配置 |
| `make perf-ooo` | 用原版 RV64IM 镜像依次运行两颗核心，对齐完成写入前的退休数，比较模拟周期 |

单独运行 `make ooo-sim` 会生成 `build/sim/ooo/test`。调试时可用 `python3 test/ooo/check.py build/sim/ooo/test isa isatest` 直接重跑向量，也可用 `COREMARK_BIN=coremark/build/coremark.bin build/sim/ooo/test` 重跑已构建的镜像。

## 生成和验证 RTL

在 `rvcorevul` 目录运行以下命令。整核的逻辑展开和优化较耗时，建议用 Release 配置构建 VUL 工具。用 `RTL_JOBS` 调整生成和编译的并行度。

```sh
make rtl-ooo
make synth-ooo
make RTL_JOBS=4 test-rtl-ooo test-rtl-ooo-diff test-rtl-ooo-priv-diff test-rtl-ooo-coremark
```

| 命令 | 检查内容 |
|---|---|
| `make rtl-ooo` | 用 `vulrtlgen --release` 在 `build/rtl-ooo/` 导出硬件，顶层为 `CoreOOO_top` |
| `make synth-ooo` | 导出硬件后，用支持 `read_slang` 的 Yosys 检查模块层次，综合到通用逻辑单元并执行 `check -assert`。可用 `YOSYS` 指定可执行文件 |
| `make test-rtl-ooo` | 用 [Main.utb](Main.utb) 生成测试顶层 `CoreOOO_sim_top` 和驱动，编译 Verilator 模型，复用 ISA 向量和乱序专项测试，另跑全部模块单测 |
| `make test-rtl-ooo-priv` | 单独运行整核特权测试，也包含在 `test-rtl-ooo` 中 |
| `make test-rtl-ooo-priv-diff` | 比较 Verilator 和 QEMU virt 的陷阱记录与数据 |
| `make test-rtl-ooo-diff` | 将 Verilator 模型的整数和浮点运算结果与 QEMU 比较 |
| `make test-rtl-ooo-coremark` | 在 vulsim 和 Verilator 上分别运行两份镜像，对照完成码、周期、退休、分支预测、访存和乱序统计，输出耗时比 |

`make synth-ooo` 会复用已生成的硬件。各整核 RTL 测试共用 `build/rtl-ooo-test/obj_dir/VCoreOOO_sim_top`。可用 `make -B test-rtl-ooo` 强制重新生成。硬件顶层保留取指和数据访存接口，存储器和程序装载由外部提供。[CoreHarness.hpp](../CoreHarness.hpp) 只参与仿真。

通用综合使用 `synth -noabc -noshare`，跳过 ABC 映射和基于 SAT 的资源共享。这个流程用于发现驱动冲突、未驱动信号和组合环路。目标工艺的面积、布线和时序需要结合具体器件与时钟约束另行评估。

## 一条指令如何通过乱序窗口

1. **取指**。每次从半字边界读取至多 8 字节，不跨越物理页边界，按实际指令长度译出至多两条指令，遇到控制转移就结束当前包。4 项 `QUEUE` 缓冲取指包。包末的控制转移交给混合预测器，预测结果随指令进入乱序窗口。
2. **重命名**。16 项环形重排序缓冲区同时保存操作数和执行结果。每条指令取得递增序号，整数和浮点寄存器名映射到最近生产者的槽位。槽位标签从 1 开始，标签为 0 表示源操作数已就绪。第二条指令能看到同一包中第一条指令刚建立的映射。
3. **发射与完成**。每拍扫描 16 个槽位的就绪状态，按年龄选出最多两条指令，送入两个执行通道。依赖未满足时继续寻找独立指令。乘法、除法分别使用延迟为 3 和 12 的 `PIPELINE`，完整序号与结果一起返回。除法将 64 步移位、比较和条件减法展开后分配到 12 级流水线。浮点请求使用子模块握手。消费者在生产者的槽位回收前取得结果。
4. **访存与提交**。普通读可以提前发出，普通写在退休后由写缓冲排出。更新 CSR 和报告异常都要等到队首。每拍最多提交两条，控制转移、写内存和原子操作结束当前提交组。
5. **恢复**。分支提交时核对预测。误预测清空年轻指令和取指队列，丢弃重命名映射，从已提交的寄存器状态重新取指。新的序号继续递增。被冲刷的乘除法或浮点操作即使晚到，也无法写入已复用的槽位。

例如 [window.S](window.S) 先发出除法，紧接着读取商。后续独立指令可以越过尚在等待商的指令，并覆盖同一架构寄存器名。测试同时检查原消费者读到的旧版本、覆盖后的新版本和实际发生的越过次数。[speculation.S](speculation.S) 在错误路径发起浮点除法，检查迟到的结果和异常标志不会进入架构状态。

## 混合分支预测

[BranchFrontend](../../src/ooo/BranchFrontend.vul) 参考了[香山昆明湖的分支预测单元](https://docs.xiangshan.cc/projects/design/zh-cn/kunminghu-v2r2a/frontend/BPU/)中目标预测、方向预测和返回地址预测的分工。这里每拍只预测一个控制转移，译码后直接选择下一取指地址。省略了多级覆盖预测、统计校正器和专用间接跳转预测器。

| CoreOOO 参数 | 默认值 | 作用 |
|---|---:|---|
| `BTB_WAYS` | 2 | 每组的目标项数。共 128 组，按半字地址索引，组内使用 FIFO 替换 |
| `ENABLE_RAS` | 1 | 启用 16 项返回地址栈。设为 0 时所有间接跳转都使用 BTB |
| `ENABLE_TAGE` | 1 | 启用历史方向预测。设为 0 时使用 BTB 中的两位饱和计数器，未命中时预测不跳转 |

### 下一取指地址

- **直接跳转**用当前 PC 加立即数。**条件分支**先预测方向，预测跳转时优先查 BTB 目标，未命中时用译出的立即数计算。顺序地址按实际指令长度加 2 或 4。
- **间接跳转**默认使用 BTB 记录的上次目标，未命中时继续顺序取指。满足返回提示且栈非空时改用栈顶地址，加上 JALR 立即数并清零最低位。
- **调用与返回**按 x1 和 x5 的链接寄存器提示操作。JAL 或 JALR 写入链接寄存器时压入顺序地址。JALR 从链接寄存器读取目标且目的寄存器与源不同，先弹栈。两个链接寄存器互换时先弹后压。栈满时覆盖最老项，栈空时忽略弹出。

### 条件分支方向

基础表有 1,024 个两位计数器，初值弱不跳转。四张带标签的表各有 256 项，分别使用最近 4、10、24 和 56 次条件分支的历史。每张表把半字地址和折叠历史混合，分别生成 8 位索引和 12 位标签。各表通过 `MAP` 的两个读端口同时服务取指和退休，写入在下一拍生效。

1. **选择**。最长历史命中的三位计数器提供主预测，次长命中提供备选，缺失时依次回退到基础表。新分配的弱表项尚未证明有用时，用全局四位计数器选择是否改用备选。
2. **训练**。只在退休时按实际方向更新基础表和命中的主表。主备预测不同时，根据主预测是否正确调整有用度，弱项还会训练主备选择。若这期间原表项被替换，标签不符就跳过该项的写入。
3. **分配**。方向出错时，在更长历史中依次寻找空项或有用度为零的冲突项，至多分配一项，初始化为偏向实际方向的弱预测。无项可分配时降低更长历史表项的有用度。

### 误预测恢复

取指包入队才推进推测历史和推测栈。退休时用更新前的已提交历史重算查表位置，再按实际结果推进已提交状态。历史位表示下一 PC 是否偏离顺序地址。目标恰好等于顺序地址时，即使方向猜错也不需要冲刷流水线，两份历史仍保持一致。

本核在退休时处理重定向，清空所有年轻指令。预测的下一 PC 出错时，先保留本条指令的实际效果，再用已提交历史和栈覆盖推测状态。FENCE.I 和精确异常也恢复推测状态。错误路径不会训练预测表。这种做法依赖按序退休和全量冲刷，若将来改成执行时提前重定向，还需保留未退休的较老分支状态。

[FrontendMain.utb](FrontendMain.utb) 单独检查组冲突、同拍读写、栈绕回、错误路径恢复和标签替换。[branches.S](branches.S) 在整核上交替使用 16 位和 32 位调用，检查嵌套返回、延迟分支后的错误路径调用、FENCE.I 和协程切换。[check.py](check.py) 另用交替方向循环核对累加和与预测效果，并在两种访存时序下重复一段伪随机分支序列，检查最长历史表、备选预测和误预测恢复。

## 异步访存

[LSU](../../src/ooo/LSU.vul) 参考了[香山昆明湖的访存流水线](https://docs.xiangshan.cc/projects/design/zh-cn/kunminghu-v3/memblock/LSU/)中存储队列、已提交写缓冲和按字节转发的分工。这里的异步指请求和应答分离。核心和 LSU 使用同一时钟。普通读可以在指令退休前发出，几笔读可以同时等待内存，先返回的结果先唤醒消费者。退休仍按程序顺序进行。

### 端口约定

| 端口 | 每周期的行为 |
|---|---|
| `dmem(addr, write, data, mask, id, accepted)` | 至多发出一次请求。`addr` 是 8 字节对齐的地址，`mask` 的第 0 位对应最低地址。写数据按字节位置对齐。只有 `accepted` 为真才算接收，拒绝时不得产生任何副作用，下一拍重新仲裁 |
| `dmem_response(valid, id, data)` | LSU 每拍查询一次。每笔接收的读必须在后续某拍恰好返回一次。用原 ID 指明请求，数据放在对应字节位置。返回可以乱序，同一拍可接收新请求 |
| `memory_counters()` | 统计提前读、全转发、部分合并、等待写数据、丢弃过期返回、提交到写缓冲和写缓冲满的情况 |

读 ID 为 0 至 3，从请求接收起保留到返回。读值以接收时的内存为准。写一旦接收，之后接收的读就能看到更新，写没有单独的返回。复位时，外部存储系统也需要清除旧请求。默认地址范围 `[0, RAM_BYTES)` 为允许推测读取的普通内存，`RAM_BYTES` 默认为 131072，另有 `IO_BASE` 处的 8 字节强序设备窗口。替换存储器时需按实际的连续 RAM 范围设置参数，并以 4 KiB 为页边界。物理范围、页表读端口与访问故障见[地址转换与物理端口](privilege.md#地址转换与物理端口)。

### 从发射到退休

1. **选择读**。读写队列共用 16 个 ROB 槽位。[OooBackend](../../src/ooo/OooBackend.vul) 通过 [OooMemory](../../src/ooo/OooMemory.vul) 把有效地址、写数据和就绪状态交给 LSU。普通写可以先算地址，再等待数据。LSU 按年龄选择最老的未发送读，遇到地址未知的访存就停止向后选择。地址已知且没有字节重叠时，读可以越过还在等待数据的写。
2. **合并数据**。先检查 4 项已提交写缓冲，再按程序顺序检查 ROB 中比该读更老的写。每个字节取最后一次覆盖它的值。重叠写还未取得数据时，该读留在窗口重试。全部字节命中时直接完成。部分命中时，把待转发的字节和掩码保存在读 ID 对应的表项，等内存返回再合并。最后处理符号扩展和单精度浮点装箱。
3. **处理返回**。读 ID 定位表项，表项记录完整的 ROB 序号。预测失败会让错误路径的序号失效，但保留在途读的 ID。即使原槽位已经复用，迟到的结果也只能释放 ID，不能改写新指令。内存返回和完全转发共用一个完成端口，返回优先。
4. **提交写**。只有队首的普通写可以进入写缓冲，入队后即可退休。写缓冲按序排出，遇到背压保留数据，缓冲满时暂停新写的退休。读和排出的写竞争同一个端口，持续竞争时交替获得机会。误预测清空年轻指令时，已提交的写仍须完成。
5. **维护强序**。MMIO、LR/SC 和 AMO 到达队首且在途读和写缓冲排空后才访问内存。AMO 读到旧值后独占端口，直到更新被接收。FENCE、FENCE.I 和精确异常也等待排空。FENCE.I 另外清空已取指令并重新取指。

例如 [lsu.S](lsu.S) 让一条双字写等待除法结果，再用半字写和字节写覆盖部分数据。三条写跨越 ROB 尾部，依赖它们的双字读应得到 `0x77ff0021`，另一个地址的读可以提前发出。测试还会让写缓冲连续遭遇背压，检查未被写覆盖的字节来自原内存。

### 复现并发访存

[LSUMain.utb](LSUMain.utb) 直接把队首设在 64 位序号即将回绕的位置，检查两条不同 ID 的读逆序返回时，旧写排空后保留的字节仍能正确合并。`test-ooo` 与 `test-rtl-ooo` 分别在两条路径运行这项独立测试。整核 LSU 专项包含在 `test-ooo-gc` 和 `test-rtl-ooo` 中。单独复验时运行以下命令。

```sh
make test-ooo-lsu test-rtl-ooo-lsu
make ooo-sim
python3 test/ooo/check.py build/sim/ooo/test lsu riscv64-unknown-elf-
make ooo-gc-bin
for n in 1 4; do
    OOO_LATENCY=12 OOO_READ_LIMIT=$n COREMARK_BIN=build/coremark-gc/coremark.bin build/sim/ooo/test
done
```

驱动默认接受所有请求，读延迟为 2 周期。`OOO_READ_LIMIT` 可以把测试内存允许的在途读数限制在 1 至 4 笔。固定 12 周期读延迟时，以上两次运行分别需要 7,527,260 和 5,501,520 周期，都退休 3,681,181 条指令。这个对照只改变内存的接收能力。

设置非零 `OOO_SEED` 可启用可重复的随机拒绝。读延迟在 `OOO_LATENCY` 基础上额外增加 0 至 `OOO_JITTER - 1` 周期，随机模式默认 `OOO_JITTER=9`，设为 0 可关闭抖动。`OOO_SLOW_FIRST` 给第一笔读增加指定周期，`OOO_BLOCK_WRITES` 拒绝最初指定次数的写请求。`OOO_TRACE` 指定访存日志路径，依次记录周期、事件（L 请求读、R 返回读、S 接收写）、ID、地址。返回事件按 ID 匹配，地址列为 0。

[check.py](check.py) 检查读 ID 复用、返回乱序、错误路径 MMIO、写缓冲排空和原子操作。另有 8 个固定种子的随机程序，以顺序执行的字节数组为参考，比较所有读的输出和最终内存。

## 驱动与检查点

[Main.utb](Main.utb) 连接 [CoreHarness.hpp](../CoreHarness.hpp) 提供的 128 KiB 存储空间。[check.py](check.py) 给 JSON 测试使用独立的指令和数据区，并在最后追加 EBREAK。核心必须在该地址精确停止，以免双提交越过检查点。汇编及 CoreMark 使用统一内存。取指越界会记录指令访问故障。只有指令到达队首才报告异常，被冲刷的指令不会触发陷阱。

[compressed.S](compressed.S)、[atomic.S](atomic.S) 和两个乱序用例各运行三种内存时序，包括两组可重复的随机背压。另有 18 种 AMO.W/D 操作的返回值和内存检查。除法测试让多条指令同时在流水线中执行，用 Python 整数运算核对 80 项商和余数，覆盖除零、最小负数除以 −1、截断方向和字操作的符号扩展。QEMU 差分测试让相同 ELF 程序在 Linux 用户态写出结果，在本模型中则停在对应的 ECALL，直接比较写出缓冲区。

### 流水线差分

[流水线测试](pipeline.py)把中间结果写到独立的内存区域。即使后续指令覆盖了同名寄存器，也能根据第一个不同的结果定位出错的指令。`test-ooo-diff` 和 `test-rtl-ooo-diff` 都会运行这套检查。

- **浮点运算**。对 885 组输入逐条比较结果位和 `fflags`。覆盖五种舍入模式、非正规数、无穷、NaN、正负零、错误的 NaN 装箱，以及双精度转单精度时最小正规数附近的边界。每条运算后用一条 CSR 指令读取并清空异常标志。
- **浮点状态**。连续切换 `frm`，交替使用动态舍入和指令中指定的舍入模式，对同一寄存器进行单、双精度转换。依次触发不精确、除零、无效操作、上溢和下溢，检查异常标志逐步累积、按位清除和全部清除的结果。
- **混合依赖**。8 个程序反复读写同一小组寄存器，交错发射整数、压缩、乘除、分支、浮点访存、LR/SC 和 AMO 指令。程序轮换使用四种总线时序，覆盖单个在途读、首个读响应长时间延迟、乱序返回和连续拒绝写请求。每个程序核对 768 个中间值和 16 个内存字，同时检查是否真的发生双发射、双退休、越过等待指令、分支冲刷和字节转发。
- **中断恢复**。在[特权测试](privileged.py)中，先记录一次无中断运行的总线时序，再在请求和应答前后以及长延迟运算期间注入中断。处理程序在入口读取 `instret`，利用被中断程序没有分支且每条指令均为 4 字节的特点，逐次核对 `sepc`。同时检查处理程序只执行一次，退休数只增加处理程序的指令数，设备读写和原子操作没有重复。此项随 `test-ooo-priv` 和 `test-rtl-ooo-priv` 运行。

需要扩大随机覆盖时，在 `make ooo-sim` 后运行以下命令。扩展测试用 64 批输入核对 56,640 组浮点结果与异常标志，并用 256 个混合依赖程序核对 200,704 个中间结果和内存字。随机种子固定，失败后可按输出中的批次或种子复现。

```sh
python3 test/ooo/pipeline.py build/sim/ooo/test riscv64-unknown-elf- --extended
```

## CoreMark 测量

以下结果使用默认 2 KiB 工作区和 10 轮迭代。两颗核心的内存均不施加背压。五级核心的读同拍返回，乱序核心的读在 2 周期后返回。RV64GC 镜像额外链接 [CRC 校验函数](verify.c)，单独放在 `build/coremark-gc/`，不覆盖原版镜像。

| 核心与镜像 | 模拟周期 | 观测到的退休数 | CPI | 分支误预测 |
|---|---:|---:|---:|---:|
| 五级动态预测，RV64IM | 4,456,162 | 3,681,166 | 1.210530 | 100,218 |
| 双发射乱序，RV64IM | 2,668,781 | 3,681,167 | 0.724982 | 39,269 |
| 双发射乱序，RV64GC 加 CRC 检查 | 2,667,212 | 3,681,181 | 0.724553 | 39,106 |

五级核心在 MEM 级发出完成写入，此时该指令还没到写回级。乱序核心在提交时发出完成写入，因此计数多一条。`perf-ooo` 检查两者写入前都退休了相同数量的指令。表中的周期数反映这两种模型的执行时序，时钟频率、硬件面积和缓存延迟都不在比较范围内。裸机移植使用合成计时器，不能从这些数字推导官方 CoreMark/MHz 分数。

### 逐项启用预测器

`make -j4 perf-ooo-bpu` 使用同一份 [Main.utb](Main.utb) 生成四种配置。第一组将 `BTB_WAYS` 设为 1，关闭 RAS 和 TAGE，复现原来的直映预测器。之后依次改成双路、开启 RAS、开启 TAGE。每种配置从复位开始，对同一镜像核对完成码、退休数和控制转移总数。

| 镜像 | 预测器 | 模拟周期 | 误预测 | 准确率 | MPKI | 周期减少 |
|---|---|---:|---:|---:|---:|---:|
| RV64IM | 直映 BTB | 2,943,269 | 84,231 | 87.932% | 22.882 | — |
| RV64IM | 双路 BTB | 2,902,891 | 77,281 | 88.927% | 20.994 | 1.37% |
| RV64IM | 双路 BTB + RAS | 2,884,139 | 73,600 | 89.455% | 19.994 | 2.01% |
| RV64IM | 双路 BTB + RAS + TAGE | 2,668,781 | 39,269 | 94.374% | 10.668 | 9.33% |
| RV64GC | 直映 BTB | 2,924,696 | 81,009 | 88.393% | 22.006 | — |
| RV64GC | 双路 BTB | 2,896,809 | 75,986 | 89.113% | 20.642 | 0.95% |
| RV64GC | 双路 BTB + RAS | 2,878,052 | 72,285 | 89.643% | 19.636 | 1.59% |
| RV64GC | 双路 BTB + RAS + TAGE | 2,667,212 | 39,106 | 94.397% | 10.623 | 8.80% |

准确率以退休的控制转移为分母，误预测按下一 PC 不符统计。MPKI 为每千条退休指令的误预测数。周期减少相对于同一镜像的直映 BTB。`frontend_stats()` 还把条件分支方向错误和间接跳转目标错误分开统计，驱动在 `BPU` 行输出。

以 RV64GC 为例，加入 RAS 后，间接跳转目标错误从 3,986 次降到 285 次，18,310 次使用栈的返回均预测正确。随后加入 TAGE，条件分支方向错误从 72,000 次降到 38,821 次。四张历史表共提供 371,424 次主预测，其中最长历史表提供 22,989 次。两个镜像来自同一个工作负载，测量结果只反映此程序在当前时序模型下的表现。

## 模型边界

核心从 M 模式启动，按[特权模式和虚拟内存](privilege.md)中的约定处理陷阱和地址转换。普通测试在第一次同步异常入口采样，特权测试继续执行处理程序。此处单核配置使用外部访存端口。多核配置与一致性协议见[集群测试](../cache/README.md)。对地址尚未就绪的访存采用保守等待，省略访存依赖预测和违例回滚。外部内存接口没有总线错误返回。LR/SC 保留和原子读改写只针对本核的单一内存端口。
