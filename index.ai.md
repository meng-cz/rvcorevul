# rvcorevul 代码索引

[Makefile](Makefile) 从 `src` 加载工程，各核的仿真入口在同名的 `test` 子目录。构建和仿真产物写入 `build`。

## 五级顺序核

- [Core](src/inorder/Core.vul) 连接无缓存端口和 [CorePipeline](src/inorder/CorePipeline.vul)。[CoreDynamic](src/inorder/CoreDynamic.vul) 和 [CoreStatic](src/inorder/CoreStatic.vul) 分别选择动态和静态分支预测。
- [BranchPredictor](src/inorder/BranchPredictor.vul) 实现半字标签的分支预测。[CachedCore](src/inorder/cache/CachedCore.vul) 连接流水线与 [CacheHierarchy](src/inorder/cache/CacheHierarchy.vul)。
- [test/inorder](test/inorder/) 包含 [ISA 检查点](test/inorder/ISAMain.utb)、[流水线冒烟测试](test/inorder/SmokeMain.utb)、[缓存测试](test/inorder/cache/) 和 [CoreMark 配置脚本](test/inorder/coremark/cache_config.py)。[顺序核索引](src/inorder/index.ai.md) 说明各级时序和外部接口。[整核测试](test/inorder/README.md) 通过 [Main.utb](test/inorder/Main.utb) 和 [regress.py](test/inorder/regress.py) 检查 GC、特权程序及 QEMU 签名。

## 双发射乱序核

- [CoreOOO](src/ooo/CoreOOO.vul) 连接取指前端和 ROB 后端。[模块索引](src/ooo/index.ai.md) 记录模块职责、状态和同拍更新顺序。
- [Main.utb](test/ooo/Main.utb) 使用 [CoreHarness.hpp](test/CoreHarness.hpp) 驱动整核。[check.py](test/ooo/check.py) 检查 ISA、访存与预测，[pipeline.py](test/ooo/pipeline.py) 检查数据依赖和浮点行为，[privileged.py](test/ooo/privileged.py) 检查特权级与地址转换。
- [regress.py](test/ooo/regress.py) 统一运行模块单测，单项复现和模块名见[测试入口表](test/ooo/README.md#逐模块回归)。运行 `make test-ooo test-rtl-ooo` 可一并检查单元与整核。QEMU 差分、CoreMark 和通用综合见[测试说明](test/ooo/README.md)。

## 共用代码和数据

- [header.uh](src/header.uh) 定义工程类型、配置、基础译码和运算函数。两颗核心分别实例化 [MDU](src/common/MDU.vul)、[FPU](src/common/FPU.vul)、[PageWalker](src/common/PageWalker.vul) 和 [Privilege](src/common/Privilege.vul)。[FPUMain.utb](test/fpu/FPUMain.utb) 单独验证浮点运算。FPU 内部使用 [FPUArithmetic](src/common/FPUArithmetic.vul) 和 [FPDivSqrt](src/common/FPDivSqrt.vul)。
- [isatest](isatest/README.md) 保存 ISA 向量。[coremark](coremark/README.md) 构建裸机镜像，[CoreMarkHarness.hpp](test/CoreMarkHarness.hpp) 提供镜像装载、完成码和统计检查。
