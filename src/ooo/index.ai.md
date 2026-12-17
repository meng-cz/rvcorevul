# RV64GC 乱序核代码索引

[CoreOOO.vul](CoreOOO.vul) 是仿真与硬件共用的顶层，保存 `CoreStatus` 和 4 项取指队列，连接前端、后端及外部端口。VULCPP 从 `PROJECT("..")` 指定的工程目录查找子模块。乱序核专用模块集中在本目录，跨模块的数据类型和公共函数定义在 [src/header.uh](../header.uh)。

## 模块与状态

| 模块 | 职责与下级模块 |
|---|---|
| [OooFetch](OooFetch.vul) | 用指令侧 [PageWalker](../common/PageWalker.vul) 翻译 PC，保留跨页指令的低半字，驱动译码和 [BranchFrontend](BranchFrontend.vul) 的预测、训练与恢复 |
| [OooDecode](OooDecode.vul) | 展开压缩指令，调用公共译码函数，按指令长度和控制转移边界生成 `OooPacket` |
| [OooBackend](OooBackend.vul) | 保存 ROB、头尾序号、CSR 和乱序统计，处理结果返回、依赖唤醒、中断仲裁、槽位回收与分配 |
| [OooRename](OooRename.vul) | 保存整数和浮点架构寄存器、重命名表，按顺序提交写入并为新指令绑定源操作数 |
| [OooIssue](OooIssue.vul) | 根据 `OooCandidates` 的就绪位、屏障和功能单元需求，按年龄选出至多两条指令 |
| [OooExecute](OooExecute.vul) | 执行整数运算、分支和地址计算，调度乘除法及共享的 [FPU](../common/FPU.vul)，记录浮点请求序号 |
| [MDU](../common/MDU.vul) | 维护 3 拍乘法和 12 拍除法流水线，结果携带完整 ROB 序号 |
| [OooMemory](OooMemory.vul) | 将访存窗口交给 [LSU](LSU.vul)，并行驱动数据侧 [PageWalker](../common/PageWalker.vul) 翻译最老的待转换地址 |
| [OooRetire](OooRetire.vul) | 维护时间计数器，检查队首两条指令，通过 [Privilege](../common/Privilege.vul) 计算特权状态变化，返回退休条数、预测训练和重定向信息 |

## 同拍更新顺序

1. 顶层读取当前队首取指包。后端先收集长延迟结果，再处理访存事件。返回结果按完整序号检查是否仍属于当前窗口。
2. 退休逻辑检查连续的队首指令。ROB 为空时，中断的恢复地址取自最老的排队指令，队列也为空时使用取指 PC。
3. 后端在回收槽位前唤醒消费者。重定向清空年轻指令，保留已退休写入。发射器只查看仍在窗口内的指令。
4. 重命名先写入退休结果，再按包内顺序分配新映射。空间不足时整包保留。新入窗口的指令从下一拍起参与发射。
5. 顶层按后端决定清空或弹出取指队列，把训练和恢复信息传给前端。重定向当拍禁止取入新包。

[逐模块回归脚本](../../test/ooo/regress.py) 根据 Makefile 的清单运行独立测试。[测试入口表](../../test/ooo/README.md#逐模块回归) 列出各模块的测试文件和检查点。顶层的 [CoreMain.utb](../../test/ooo/CoreMain.utb) 使用内置指令和延迟访存，整核仿真的 [Main.utb](../../test/ooo/Main.utb) 加载外部镜像。
