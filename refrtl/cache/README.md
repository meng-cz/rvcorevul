# 原生 SystemVerilog 多核顺序核与两级一致性缓存

[InOrderCluster.sv](InOrderCluster.sv) 按 [InOrderCluster.vul](../../src/cache/InOrderCluster.vul) 的配置实例化多个 [Core.sv](../Core.sv) 和一份 [CoherentCache.sv](CoherentCache.sv)。每核有私有的 L1I、L1D，各 8 组、512 B。所有核共享 32 组、2 KiB 的 [SharedL2.sv](SharedL2.sv)。各级均直接映射，行长 64 B。原生路径直接编译 SV 源文件，独立于 VUL 的 RTL 生成器。

## 复现

在 `rvcorevul` 根目录运行。原生路径需要 Make、Clang 和 Verilator 5。两条路径一起运行还需要 `vulsimgen`、`vullib`、Python 3、RISC-V 裸机工具链和支持 POSIX FIFO 的小端主机。

```sh
make -j2 ref-cache-sv RTL_JOBS=4
make ref-cache-unit
make -j4 ref-cache-check RTL_JOBS=4
make ref-cache-speed REF_ARGS="--cpu 24 --rounds 1024 --samples 7"
```

`ref-cache-check` 自动运行缓存单测。检查和测速默认运行双核及四核，可在 `REF_ARGS` 中加 `--harts 2` 或 `--harts 4` 选择其中一组。请按主机允许的逻辑 CPU 选择 `--cpu`，也可省略绑核。可用 `VULTOOLS`、`REF_CXX`、`VERILATOR`、`OOO_CROSS` 指定工具。更换编译参数后可用 `make -B ref-cache-build` 重新构建。测速输出在 `build/ref/cache/results.json`。

## 周期约定

- L1I 命中组合返回。缺失地址在上升沿登记，回填后按当前 PC 重新查标签。若取指命中和写失效在同一拍，取指看到旧值，下一拍失效生效。
- L1D 每次提交完整的物理地址、宽度和右对齐数据，原子事务携带操作码。所有 D 请求和 I 缺失按 I0、D0、I1、D1 等顺序轮询，每拍最多处理一个已登记请求。无争用的 D 请求依次经历登记、仲裁、取回响应三拍。响应保持到调用者接收，暂停期间不会重复写入。
- L2 为非包含式写直达缓存。写缺失可以在同一拍读入旧行、合并并发布新行。持有有效 L1D 副本的核在 L2 冲突替换后仍可直接发布。写入同时失效所有匹配的 L1I 和其他核的匹配 L1D。
- LR 的保留记录独立于缓存替换。SC 匹配物理地址和宽度，每次尝试都消耗本核保留。对同一对齐双字的写入取消各核对应保留。LR/SC 和 18 种 AMO.W/D 均在仲裁点执行。核在发出请求前拦截对设备的原子操作。
- 两条路径使用 [ClusterBus.hpp](ClusterBus.hpp) 中相同的 128 KiB RAM、页表读口和 MMIO 模型。整行写入在时钟沿后提交，同拍的页表读取看到旧值。多核裸机测试的外部中断输入为零。

## 逐拍对照

[compare.py](compare.py) 通过 FIFO 传递逐拍记录。复位后和每个时钟沿后对照缓存计数、后端整行读写、设备事务及其数据，结束时逐字节比较 RAM。

- [缓存单测](CacheUnit.hpp) 直接比较两个核的四个 L1 端口请求、完成信号和返回值，覆盖并发仲裁、延迟接收、重定向、写失效、替换、设备字节通道和原子操作。独立字节数组检查 4,096 次随机更新。共通过 60,939 拍。
- 集成测试使用 VUL 顶层的只读 `observe`，在同一拍采样所有核。逐拍比较页表请求和返回、取指 PC、流水线有效位、长延迟单元状态、异常、CSR、退休和预测统计、MEM/WB 写回以及全部整数和浮点寄存器。
- 复用 [cluster.S](../../test/cache/cluster.S)、[order.S](../../test/cache/order.S) 和 [regress.py](../../test/cache/regress.py) 的镜像和签名检查。双核与四核分别运行全 M、全 S、全 U、混合 S/U，覆盖锁、伪共享、组冲突、虚拟别名、自修改代码、FENCE.I 和内存序测试。各配置的混合模式再运行设备 LR、SC、AMO 和只读页 AMO 四个异常测试。最后逐拍检查下表的四个测速镜像。共通过 20 次运行、439,844 拍。

以上拍数另加每次运行的复位检查。为检查新增观测接口的影响，另从子项目提交 `87be7ed` 单独构建未添加观测接口的 VUL 模型，运行四个测速镜像。按原驱动的 `TIMING cycles` 统计，四组的运行拍数和最终 RAM 都与下表所用模型一致。对照范围是默认缓存配置和这些输入下的可观测周期行为，尚未进行全状态形式等价证明。

## 实测吞吐量

Intel Core i9-14900K 逻辑 CPU 24，Clang 14.0.0，Verilator 5.040。两份主机程序均为 `-std=c++20 -O3 -march=native -DNDEBUG`，Verilator 另用 `-O3 --threads 1`，`OPT_FAST`、`OPT_SLOW`、`OPT_GLOBAL` 均设为 `-O3`。每个字母表示一个核的运行模式，S/U 开启 Sv39。每核执行 1,024 轮，同一行的两个程序使用完全相同的裸机镜像。

| 模式 | 集群周期 | 合计退休指令 | vulsimgen 中位耗时 | 原生 SV + Verilator 中位耗时 | vulsimgen 千拍/秒 | 原生 SV 千拍/秒 | 吞吐量比 |
|---|---:|---:|---:|---:|---:|---:|---:|
| MM | 67,152 | 49,610 | 38.984 ms | 170.039 ms | 1,722.54 | 394.92 | 4.362× |
| SU | 114,957 | 49,673 | 63.270 ms | 309.818 ms | 1,816.92 | 371.05 | 4.897× |
| MMMM | 68,976 | 98,958 | 124.663 ms | 391.254 ms | 553.30 | 176.29 | 3.138× |
| SUUU | 139,550 | 114,186 | 235.017 ms | 904.373 ms | 593.79 | 154.31 | 3.848× |

每条路径预热一次，随后交替先后顺序各运行七次。计时从复位后开始，到所有核写出完成字为止，包含存储回调、握手和停止判断，排除编译、进程启动、镜像装载、复位和结果导出。计时期间关闭逐拍记录，在每次运行后检查签名、周期数、计数器、各核最终观测状态和完整 RAM。原生驱动在低电平和上升沿求值，数据页表响应可能引发取指重定向时额外求值。

一次集群时钟推进计为一拍。吞吐量比为 SV 耗时中位数除以 vulsimgen 耗时中位数，反映本机上模型与驱动的仿真速度。[samples.json](samples.json) 保存逐次耗时、镜像与结果摘要以及各核和缓存的统计。
