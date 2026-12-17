# RV64IMFD JSON 指令测试

本目录包含 132 份由 `generate_tests.py` 机械生成的 RV64IMFD 指令与流水线集成测试：63 份原 RV64IM 测试，以及覆盖 F/D 浮点访存、全部计算类别、FMA、转换、比较、分类、位搬运、可写 `f0`、浮点 CSR、动态舍入、异常标志和关键数据相关的测试。

每份 JSON 包含：

- `name`：被测试的指令助记符。
- `instructions`：从地址 0 开始装入的 32 位指令字字符串列表。
- `expected_instret`：到达检查点时应退休的指令数；控制流测试可能小于指令列表长度。
- `expected_registers`：完整的 `x0` 至 `x31` 期望内容，均为 64 位十六进制字符串。
- `expected_float_registers`：完整的 `f0` 至 `f31` 原始位型期望内容；单精度结果包含 NaN-boxing 高位。
- `expected_fflags`、`expected_frm`：测试结束时的浮点架构状态。
- `initial_memory`：可选的初始数据存储器字节，key 为字节地址。
- `expected_memory`：可选的期望数据存储器字节，用于验证 store。

新版 VUL 运行器位于 `test/inorder/ISAMain.utb`。从仓库根目录运行：

```bash
make test-isa
make test-isa ISATEST_DIR=/path/to/isa-vectors
make test-rtl-isa
```

`make test-isa` 默认使用本目录中已提交的向量。直接运行 `build/sim/isa/test` 时，通过 `ISATEST_DIR` 环境变量指定向量目录，支持绝对和相对路径。运行器按文件名顺序执行其中的所有 `.json` 文件。修改向量生成逻辑后，可用 `python3 isatest/generate_tests.py` 重新生成向量。

`make test-rtl-isa` 使用同一组向量和测试程序，通过 Verilator 验证整核 SystemVerilog。`make test` 运行 C++ 仿真，覆盖 ISA、核心冒烟、非法指令、分支预测器、MDU、FPU 和缓存测试。构建产物位于 `build/`。
