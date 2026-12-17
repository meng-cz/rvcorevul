# rvcorevul 代码索引

本索引收录 `src` 下的 33 个设计文件、`test` 下的 42 个测试文件，以及 `refrtl` 下的原生 SystemVerilog 顺序核、缓存和对照驱动。每个源文件只列一次。共用组件的单测按被测模块归类，链接均相对于子项目根目录。

[共用组件](#共用组件) · [五级顺序核](#五级顺序核) · [原生 SV 顺序核](#原生-sv-顺序核) · [顺序核单核缓存](#顺序核单核缓存) · [双发射乱序核](#双发射乱序核) · [多核一致性缓存](#多核一致性缓存) · [整核测试与裸机程序](#整核测试与裸机程序)

## 共用组件

两种核心分别实例化乘除法器、浮点单元、特权单元和指令侧、数据侧各一个页表遍历器。表中测试入口直接实例化对应模块。

| 设计文件 | 职责 | 测试入口与检查点 |
|---|---|---|
| [header.uh](src/header.uh) | 定义流水级、ROB、CSR、地址翻译和缓存事务类型。提供 `expand_c`、`core_decode`、整数运算、浮点解包、字节合并和 AMO 函数 | 通过两核的译码、执行及访存测试覆盖 |
| [MDU.vul](src/common/MDU.vul) | 乘法和除法分别使用 3 拍和 12 拍 `PIPELINE`，结果携带请求序号 | [MDUMain.utb](test/inorder/MDUMain.utb) 检查随机与边界值、响应延迟。[MulDivMain.utb](test/ooo/MulDivMain.utb) 检查连续发射、气泡、序号和复位 |
| [FPU.vul](src/common/FPU.vul) | 按操作类型解包源操作数并调度子单元。直接返回的结果跳过宽位规格化与舍入计算，保持原有响应拍数 | [FPUMain.utb](test/fpu/FPUMain.utb) 检查单、双精度结果、舍入模式、标志和握手延迟 |
| [FPUArithmetic.vul](src/common/FPUArithmetic.vul) | 加减、乘法与融合乘加。三级流水线计算 53×53 位有效数乘积，保留全部 106 位供后续运算 | [ArithMain.utb](test/ooo/ArithMain.utb) 检查未舍入结果、融合符号、特殊值和响应保持 |
| [FPDivSqrt.vul](src/common/FPDivSqrt.vul) | 迭代执行浮点除法和平方根 | [DivSqrtMain.utb](test/ooo/DivSqrtMain.utb) 检查 64 步迭代、规格化、粘滞位、忙碌和复位 |
| [PageWalker.vul](src/common/PageWalker.vul) | 支持 Bare、Sv39、Sv48，检查地址、叶子权限、大页对齐和 A/D 位 | [WalkerMain.utb](test/ooo/WalkerMain.utb) 检查 PTE 地址、取消重启、SUM、MXR、大页和访问故障 |
| [Privilege.vul](src/common/Privilege.vul) | 计算 CSR 访问及 M/S/U 模式转换，处理陷阱、委托、中断和返回 | [PrivilegeMain.utb](test/ooo/PrivilegeMain.utb) 检查 CSR 权限、WARL、向量入口、MRET 和 SRET |

## 五级顺序核

| 设计文件 | 职责 | 测试入口与检查点 |
|---|---|---|
| [CorePipeline.vul](src/inorder/CorePipeline.vul) | 保存流水级、整数与浮点寄存器、CSR 和计数器。默认从 PC 0 进入 M 模式，FS 为 Initial | [inorder/Main.utb](test/inorder/Main.utb) 驱动外部程序，模拟有延迟的阻塞访存和中断 |
| [Core.vul](src/inorder/Core.vul) | 无缓存封装。把 `iaccess`、`daccess` 适配到同拍取指 `ifetch` 和握手数据端口 `dmem` | [ISAMain.utb](test/inorder/ISAMain.utb) 核对 ISA 向量。[IllegalMain.utb](test/inorder/IllegalMain.utb) 检查非法指令的异常码、PC、原码和异常值 |
| [CoreDynamic.vul](src/inorder/CoreDynamic.vul) | 启用动态分支预测的无缓存顶层 | [SmokeMain.utb](test/inorder/SmokeMain.utb) 对照动态和静态预测下的周期、退休数、预测和访存结果 |
| [CoreStatic.vul](src/inorder/CoreStatic.vul) | 关闭动态预测，使用顺序取指 | [CoreMarkMain.utb](test/inorder/coremark/CoreMarkMain.utb) 默认连接 CoreDynamic，可切换为 CoreStatic 进行比较 |
| [BranchPredictor.vul](src/inorder/BranchPredictor.vul) | 双读端口 `MAP` 实现 BTB。按字索引，以半字地址作标签，IF 预测与 EX 训练同拍读旧值 | [PredictorMain.utb](test/inorder/PredictorMain.utb) 检查同拍读写、压缩指令标签、冲突替换和复位 |

### 流水级与异常边界

1. IF 和 ID 之间用两项 `QUEUE` 暂存取指结果。队列有空间时，EX 或 MEM 等待期间仍可继续取指。ID 接收时弹出一项，分支、异常和中断重定向清空队列。IF 用指令侧 PageWalker 翻译半字对齐的 PC。物理取指接口仍按 4 字节对齐。若 32 位指令从高半字开始，先保存低 16 位，再翻译和读取下一半。第二次访问故障时，xepc 指向原指令，xtval 指向 PC+2。重定向清空暂存的半字。
2. ID 能接收有效指令时才用 `header.uh` 的 `expand_c` 和 `core_decode` 处理 RV64GC，同时保留指令原码。检查整数与浮点加载依赖，LR、SC 和 AMO 的目的寄存器也需要等待访存结果。
3. EX 计算地址和跳转目标，按原指令长度生成链接地址，训练分支预测器。MDU 和 FPU 分别实例化。顺序核一次等待一条长延迟指令，冲刷后丢弃未完成指令的返回值。
4. MEM 用数据侧 PageWalker 检查访问权限。发起阻塞访问后保持物理地址，AMO 的读与写之间禁止插入中断。LR/SC 按物理地址和宽度检查保留。单核路径假设独占内存，集群模式由 CoherentCache 统一管理保留。
5. WB 写回上一条不可撤销的结果。MEM 到 WB 的边界调用 Privilege 处理 CSR、异常、中断和返回。重定向优先于年轻指令发射，异常指令不写回。

单核顶层的 `interrupts` 使用 mip 位号，`ipte` 和 `dpte` 同拍返回自然对齐的 64 位物理内存数据。Bare 模式且关闭外部中断时可将三个输入接零。`privilege()` 返回 `CoreCsrs`，同步异常使 `status().error_pending` 有效一拍，随后核心继续在陷阱向量执行。

单核物理 RAM 默认从零开始，容量为 128 KiB。8 字节设备窗口默认位于 `0x10000000`，无缓存顶层通过 `IO_BASE` 设置，带缓存顶层通过 `MMIO_ADDR` 设置。

## 原生 SV 顺序核

默认与无缓存 `CorePipeline` 逐拍对照，`COHERENT=1` 时通过 L1I 和 L1D 接入下述多核系统。原核的 `writeback` 查询只读取 MEM/WB 寄存器。构建、运行和计时方法见[参考核说明](refrtl/README.md)。

| 文件 | 职责 |
|---|---|
| [Core.sv](refrtl/Core.sv) | 单核顶层，取指队列、跨字拼接、旁路、互锁、原子访存、退休和重定向 |
| [CoreTypes.sv](refrtl/CoreTypes.sv) · [CoreOps.sv](refrtl/CoreOps.sv) | 流水级与端口类型、常量、RV64C 展开、译码、ALU 和执行辅助函数 |
| [Predictor.sv](refrtl/Predictor.sv) · [PageWalker.sv](refrtl/PageWalker.sv) | 直接映射分支目标表，以及指令、数据各自使用的 Sv39/Sv48 页表遍历器 |
| [Privilege.sv](refrtl/Privilege.sv) · [MulDiv.sv](refrtl/MulDiv.sv) | CSR 访问、特权切换、陷阱处理及带符号与无符号乘除 |
| [Fpu.sv](refrtl/Fpu.sv) · [FpOps.sv](refrtl/FpOps.sv) | 单双精度多周期浮点数据通路、解包、特殊值和舍入 |
| [Main.utb](refrtl/Main.utb) · [main.cpp](refrtl/main.cpp) · [Ports.hpp](refrtl/Ports.hpp) | 两种仿真入口和 Verilator 打包端口读取 |
| [Bus.hpp](refrtl/Bus.hpp) | 两条路径共用的存储模型适配、逐拍检查和计时循环 |

### 原生 SV 多核缓存

对应 `InOrderCluster.vul` 的双核和四核配置。`observe` 从各核读取同一拍的状态，保留原有 `inspect` 接口。时序约定、测试和测速见[多核对照说明](refrtl/cache/README.md)。

| 文件 | 职责 |
|---|---|
| [InOrderCluster.sv](refrtl/cache/InOrderCluster.sv) | 实例化顺序核阵列和缓存，连接中断、页表、RAM、设备及观测端口 |
| [CoherentCache.sv](refrtl/cache/CoherentCache.sv) | 私有 L1I/L1D、轮询仲裁、失效广播、保留集、原子更新和事件计数 |
| [SharedL2.sv](refrtl/cache/SharedL2.sv) | 非包含式共享 L2，整行填充、写直达和替换统计 |
| [Cache.utb](refrtl/cache/Cache.utb) · [cache.cpp](refrtl/cache/cache.cpp) · [CacheUnit.hpp](refrtl/cache/CacheUnit.hpp) | 两条路径的缓存单测入口、四端口并发激励和独立字节模型 |
| [Cluster.utb](refrtl/cache/Cluster.utb) · [cluster.cpp](refrtl/cache/cluster.cpp) | 多核 VUL 和原生 SV 驱动，同步采样各核 |
| [CachePorts.hpp](refrtl/cache/CachePorts.hpp) · [ClusterBus.hpp](refrtl/cache/ClusterBus.hpp) | Verilator 端口适配、共用 RAM 和 MMIO、逐拍比较及仿真计时 |

## 顺序核单核缓存

这条路径使用带延迟的写回缓存。多核共享内存的写直达路径见[多核一致性缓存](#多核一致性缓存)。

| 设计文件 | 职责 |
|---|---|
| [CachedCore.vul](src/inorder/cache/CachedCore.vul) | 连接 CorePipeline 和 CacheHierarchy，向外提供整行后备存储和 MMIO 端口 |
| [CacheHierarchy.vul](src/inorder/cache/CacheHierarchy.vul) | 连接 L1I、L1D、L2 和 Mem。读取页表时先查 L1D，再查 L2，最后访问外部 PTE 端口 |
| [L1I.vul](src/inorder/cache/L1I.vul) | 用 `MAP` 保存指令行。存储完成时失效同址行，回填时检查 L1D 最新副本，丢弃失效前的旧请求结果 |
| [L1D.vul](src/inorder/cache/L1D.vul) | 处理字节掩码写、脏行写回和回填，为取指及页表读取提供探测端口 |
| [L2.vul](src/inorder/cache/L2.vul) | 仲裁指令与数据请求，管理替换、分拍传输、写回和页表探测 |
| [Mem.vul](src/inorder/cache/Mem.vul) | 模拟主存访问延迟，在整行后备存储与分拍读写接口间转换，统计访问量 |

| 测试文件 | 检查点 |
|---|---|
| [cache/CacheMain.utb](test/inorder/cache/CacheMain.utb) | 独立测试 CacheHierarchy 的冷、热访问延迟、重定向、仲裁、回填和写回 |
| [RedirectMain.utb](test/inorder/cache/RedirectMain.utb) | 检查 CachedCore 的未完成取指、重定向、MMIO、脏页表项、跨行取指和 FENCE.I |
| [coremark/CacheMain.utb](test/inorder/coremark/CacheMain.utb) | 在 CachedCore 上运行 CoreMark，检查完成码并采集各级缓存统计 |

## 双发射乱序核

| 设计文件 | 职责 | 测试入口与检查点 |
|---|---|---|
| [CoreOOO.vul](src/ooo/CoreOOO.vul) | 保存 `CoreStatus` 和四项取指队列，连接前后端与外部接口 | [CoreMain.utb](test/ooo/CoreMain.utb) 用内置指令检查复位、重定向、队列背压和恢复 |
| [OooFetch.vul](src/ooo/OooFetch.vul) | 翻译 PC，保留跨页或跨缓存行指令的低半字，驱动译码和分支预测 | [FetchMain.utb](test/ooo/FetchMain.utb) 检查拼接、取消、访问故障、跳转和返回 |
| [OooDecode.vul](src/ooo/OooDecode.vul) | 展开压缩指令，按指令长度、控制转移和取指边界构造 `OooPacket` | [DecodeMain.utb](test/ooo/DecodeMain.utb) 检查双指令打包、故障、保留编码、LR 和 CSR |
| [BranchFrontend.vul](src/ooo/BranchFrontend.vul) | 管理 BTB、返回地址栈、TAGE 历史及预测恢复 | [FrontendMain.utb](test/ooo/FrontendMain.utb) 检查 BTB 替换、返回栈回绕和历史表训练 |
| [OooBackend.vul](src/ooo/OooBackend.vul) | 保存 16 项 ROB、头尾序号、CSR 和统计，处理结果返回、依赖唤醒、中断及槽位回收 | [BackendMain.utb](test/ooo/BackendMain.utb) 检查整包分配、回绕、唤醒、重定向和迟到结果 |
| [OooRename.vul](src/ooo/OooRename.vul) | 保存架构寄存器和重命名表，按提交顺序更新值，为新指令绑定源操作数 | [RenameMain.utb](test/ooo/RenameMain.utb) 检查同拍提交与分配、同包依赖、同名写、x0、f0 和冲刷 |
| [OooIssue.vul](src/ooo/OooIssue.vul) | 按年龄、就绪位、屏障和功能单元需求选择至多两条指令 | [IssueMain.utb](test/ooo/IssueMain.utb) 检查空窗口、序号回绕、屏障和资源冲突 |
| [OooExecute.vul](src/ooo/OooExecute.vul) | 执行双通道整数、分支和地址运算，调度 MDU 与 FPU，跟踪浮点请求序号 | [ExecuteMain.utb](test/ooo/ExecuteMain.utb) 检查地址异常、FS、舍入模式和带序号的长延迟回写 |
| [OooMemory.vul](src/ooo/OooMemory.vul) | 并行翻译最老的待转换地址。单核驱动 LSU，集群模式仅向 L1D 发送可提交的队首操作 | [MemoryMain.utb](test/ooo/MemoryMain.utb) 检查并发遍历、请求重试及 LR 和 AMO 的权限差异 |
| [LSU.vul](src/ooo/LSU.vul) | 管理异步读 ID、已提交写队列、逐字节转发、原子操作及设备访问 | [LSUMain.utb](test/ooo/LSUMain.utb) 检查逆序响应、跨回绕转发和满队列同拍出入 |
| [OooRetire.vul](src/ooo/OooRetire.vul) | 保存时间计数，检查最老两条指令，调用 Privilege，返回退休数、预测训练和重定向 | [RetireMain.utb](test/ooo/RetireMain.utb) 检查双提交、精确异常、浮点标志、中断和串行指令 |

### 同拍更新顺序

1. 顶层读取当前队首取指包。后端先收集长延迟结果，再处理访存事件。返回结果按完整序号检查是否仍属于当前窗口。
2. 退休逻辑检查连续的队首指令。ROB 为空时，中断的恢复地址取自最老的排队指令，队列也为空时使用取指 PC。
3. 退休推进头指针，重定向清空年轻指令。后端只唤醒剩余窗口中带依赖标签的源操作数，此时旧生产者槽位仍可读。发射器遇到屏障、窗口末尾或已选满两条时结束扫描。
4. 重命名先写入退休结果，再按包内顺序分配新映射。空间不足时整包保留。新入窗口的指令从下一拍起参与发射。
5. 顶层按后端决定清空或弹出取指队列，把训练和恢复信息传给前端。重定向当拍禁止取入新包。

单核 LSU 每拍检查迟到响应，选出可投机的加载后才扫描旁路数据。使用多端口 `QUEUE` 保存已提交的写入。`front(used)` 按年龄提供最多四条记录用于转发。每拍最多排出和插入各一条。入队就绪信号反映周期开始时的空间，因此第五个物理槽用于接纳满队列排出当拍的新写入，逻辑容量仍为四条。

## 多核一致性缓存

| 设计文件 | 连接与职责 |
|---|---|
| [InOrderCluster.vul](src/cache/InOrderCluster.vul) | 实例化 `HARTS` 个 CorePipeline。IF 按 4 字节对齐取指，MEM 等待单笔数据请求完成 |
| [OooCluster.vul](src/cache/OooCluster.vul) | 实例化 `HARTS` 个 CoreOOO。前端在行末拆分取指，数据侧绕过单核异步 LSU |
| [CoherentCache.vul](src/cache/CoherentCache.vul) | 每个 hart 持有独立的 L1I、L1D 和 LR 保留记录。轮询仲裁每拍至多处理一笔取指缺失或数据请求。读命中不回写缓存行，写入时检查匹配的副本和保留记录 |
| [SharedL2.vul](src/cache/SharedL2.vul) | 双读双写 `MAP` 用物理行地址查找数据。端口 0 回填，端口 1 更新整行并写直达。同拍写同一行时端口 1 优先，替换只计一次 |

### 端口约定

两种集群都设置 `COHERENT=1`。两级缓存按物理地址直接映射，行长 64 字节，采用写直达，L1 与 L2 之间没有包含性要求。

两个集群顶层默认 `HARTS=2`、`L1_SETS=8`、`L2_SETS=32`。集合数须为正的 2 次幂。RAM 从 0 开始，大小 `RAM_BYTES` 默认为 128 KiB，按整行配置。设备窗口 `IO_BASE` 默认为 `0x10000000`，宽 8 字节。顶层把 hart 下标传给 `HART_ID`，复位时写入只读的 `mhartid`。

| 信号 | 调用方约定 |
|---|---|
| `l1i<h>(addr, done, bytes)` | 半字对齐的物理地址。从 addr 开始返回低位对齐的至多 8 字节，行末截断。未命中时 done 为假，可改送重定向地址。填充完成后仍重新查标签 |
| `l1d<h>(op, done, value)` | 每 hart 一笔在途请求。从首次调用到 done 为真，每拍保持相同的 op。第一次调用锁存请求，完成后取走一次结果。等待期间禁止中断拆分该操作 |
| `backing_read(base, data)`、`backing_write(base, data)` | 对齐的 512 位物理 RAM 端口。同拍读旧值，时钟沿提交写入。允许同拍读改写同一行 |
| `ipte[h]`、`dpte[h]` | 各 hart 的 64 位物理页表读端口。须与后备存储使用同一份 RAM，同拍读旧值。写直达使下一拍可见已提交的 PTE |
| `device(op, value)` | 无缓存的普通读写，使用与 D 端口相同的字节地址和低位对齐数据。设备不支持 LR、SC 和 AMO，核心在发请求前报告访问故障 |
| `interrupts[h]`、`inspect(hart, state, csrs)` | 每 hart 的中断输入和状态观测。用 `hart_count()` 获取核心数，`stats()` 获取缓存统计 |

`CacheAccess.addr` 是完成权限检查且自然对齐的物理字节地址。`width` 为 1、2、4 或 8，写数据取 `data` 的低位。`store` 表示普通写。`atomic` 表示原子操作，此时宽度只允许 4 或 8，`kind` 使用指令的 funct5。LR 和 AMO 返回右对齐的原值，核心负责 RV64 的字扩展。SC 成功返回 0，失败返回 1。访问异常由核心在送入缓存前处理。

### 一致性与内存序

各 hart 仅在自己的 L1I 命中时独立取指。所有取指缺失和数据请求按轮询顺序竞争总线。数据操作在获得总线时读取当前行。若命中私有 L1D，即使 L2 已替换此行，仍可用该副本执行读改写。写入同拍更新本核 L1D、共享 L2 和 RAM，广播失效其他 hart 对应的 L1D 与全部同址 L1I。每次写均按字节掩码合并。代码发布还需遵守 Zifencei，写入方先执行数据屏障并通知接收方，接收方执行 `FENCE.I` 清除流水线中已取出的旧指令。

两种核心在 `COHERENT=1` 时按程序顺序送出显式数据访问。顺序核阻塞 MEM，乱序核仍可并行执行计算和地址翻译，数据访问等到 ROB 队首，旁路单核异步 LSU 及写缓冲。每个操作以总线授予拍的提交沿为全局排序点，普通访存、设备、AMO 和 LR/SC 全部串行化。这个选择保留完整的程序内访存顺序，覆盖 RVWMO 要求保留的顺序，也覆盖 `FENCE`、`aq`、`rl` 和 `aqrl` 所要求的顺序。轮询在有界的后备端口响应下保证持续请求能够得到处理。

A 扩展的 AMO 在一次总线事务中完成。LR 记录物理地址和宽度，保留粒度为对齐的 8 字节。匹配的 SC 还须满足地址、宽度和保留有效位检查。每次执行 SC 都清除自己的保留。任何写入同一粒度的操作都会清除所有相关保留，即使写入值未变。缓存替换、普通读取和其他粒度的写入不影响保留。

此模型使用同拍响应的后备端口，没有 DMA、外部一致性代理或总线错误输入。所有参与一致性的写入必须经过 L1D。默认单核模式 `COHERENT=0` 使用原访存端口，直接实例化核心的工程也需连接未启用的端口，接线示例见顺序核的 `Core` 和乱序核的整核测试入口。

### 缓存与集群测试

| 测试文件 | 检查点 |
|---|---|
| [cache/CacheMain.utb](test/cache/CacheMain.utb) | 直接驱动两组 L1I/L1D，检查两级命中、同组替换、写失效、LR/SC、18 种 AMO、四端口竞争和随机更新 |
| [ClusterMain.utb](test/cache/ClusterMain.utb) | 为两种集群提供统一 RAM、页表与设备模型，按 hart 读取状态，输出缓存统计和内存镜像 |
| [cluster.S](test/cache/cluster.S) | M/S/U 裸机启动、跨地址空间共享、原子取票、自旋锁、伪共享、代码发布和访问异常。测速时加入整数与浮点乘积校验 |
| [order.S](test/cache/order.S) | 由 cluster.S 引入。双核检查带屏障的存储缓冲、带数据依赖的加载缓冲和消息传递，四核检查独立写入的观察顺序 |

## 整核测试与裸机程序

### 主机端与整核入口

| 测试文件 | 职责 |
|---|---|
| [CoreHarness.hpp](test/CoreHarness.hpp) | 两种无缓存核心共用的主机模型，负责镜像加载、访存延迟和乱序应答、中断注入、陷阱停止与状态导出 |
| [CoreMarkHarness.hpp](test/CoreMarkHarness.hpp) | 提供 CoreMark 内存映像、读写接口、完成码检查和运行统计 |
| [ooo/Main.utb](test/ooo/Main.utb) | 连接 CoreOOO 与主机模型，加载外部程序，输出架构状态、分支预测、发射、退休和 LSU 统计 |
| [verify.c](test/ooo/verify.c) | 在 RV64GC CoreMark 完成前检查链表、矩阵和状态机 CRC、迭代次数与错误码 |

### 单核汇编程序

| 测试文件 | 覆盖场景 |
|---|---|
| [atomic.S](test/ooo/atomic.S) | LR/SC 的 W/D 形式、重复 SC、同址写失效、屏障及周期和退休计数 |
| [branches.S](test/ooo/branches.S) | 混合长度调用、嵌套返回、错误路径恢复，以及 x1 与 x5 之间的协程切换 |
| [compressed.S](test/ooo/compressed.S) | 半字边界的 32 位指令、压缩整数与浮点访存、栈寻址、分支和链接地址 |
| [lsu.S](test/ooo/lsu.S) | 存储数据或地址迟到、重叠写转发、独立读越过旧写及 ROB 回绕 |
| [privilege.S](test/ooo/privilege.S) | 建立 Sv39 或 Sv48 页表，从 M 进入 S/U，处理陷阱并留存签名，支持 QEMU 对照 |
| [speculation.S](test/ooo/speculation.S) | 错误路径浮点异常、存储与非法指令，检查槽位复用、动态舍入和标志 |
| [window.S](test/ooo/window.S) | 长延迟依赖、同名写、独立指令旁路、分支冲刷、序号回绕和迟到结果 |
