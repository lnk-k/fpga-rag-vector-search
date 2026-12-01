# 基于 FPGA 的 RAG 向量检索加速引擎 · 开发日志

## 2026-11-30 · 项目立项

**当前进度**　已记录项目目标与技术路线，尚未开展 RTL 实现、仿真或上板测试。

**项目目标**　在 Nexys A7（Artix-7）上用 Verilog 实现高维向量的相似度计算与硬件 Top-K 检索，面向 1 万至 10 万条向量，并将返回的候选文档接入已有 RAG 系统。英文名称为 *FPGA-Accelerated Vector Search Engine for RAG*，预计开发周期为 8–12 周。

**初始设计**

- PC 负责生成 embedding 和定点量化。查询向量缓存在 FPGA 内，数据库向量存放在板载 DDR2。
- 计划通过 DDR2 突发读取和 BRAM 乒乓缓存向可配置并行度的 MAC 阵列供数。以 DSP48E1 实现乘加，经流水线加法树归约得分，再由硬件 Top-K 模块选出候选项，返回 PC 重排与生成。
- 以余弦相似度为目标，评估 INT8 和 INT16 的精度与资源开销。IVF-PQ 列为进阶方向。主机通信候选接口为 UART 和 Ethernet。
- 硬件工具为 Vivado，软件环境包括 Python、C++、PyTorch、NumPy 和 FAISS。计划在同一数据集上对比 CPU 与 FPGA 的延迟、吞吐量和召回率，结合资源利用率与 DDR2 实际读带宽定位瓶颈。

**参考线索**　项目提出时列出的论文为《Co-design Hardware and Algorithm for Vector Search》（SC 2023），书目信息待核对。

**下一步**　确认手头 Nexys A7 的具体型号、首个数据集、向量维度和 K 值，再建立浮点与定点软件参考结果，供后续 RTL 仿真逐项比对。

## 2026-11-30 · 核对板卡资料与 Vivado 环境

- 板载初始工程 `Nexys-A7-100T-OOB.xpr` 的 BoardPart 指向 Digilent Nexys A7-100T，Part 为 `xc7a100tcsg324-1`。后续工程按此器件建立。资料夹内另有 Nexys4 DDR 示例。
- A7 示例的 MIG 配置 `mig_a.prj` 指定 DDR2 器件 `MT47H64M16HR-25E`，数据位宽为 16 位，可作为后续 DDR2 控制器配置参考。
- 项目目录内有 2024.2 统一安装介质。本机已安装 Vivado，当前 PowerShell 未直接解析到 vivado 命令。通过完整路径运行 `E:\Xilinx\Vivado\2024.2\bin\vivado.bat -version`，输出 v2024.2（64-bit）、SW Build 5239630，退出码为 1。本次只核对版本，综合、仿真及板卡连接仍待验证。

## 2026-11-30 · 拟定开发计划

新增 PLAN.md，拟按 10 周主线加 2 周机动实施。先冻结整数参考并独立验证 DDR2，再集成 MAC、Top-K 和 UART，按 1 万与 10 万条两档验收，最后接入 RAG 并对比 CPU。384 维、INT8、K=10 为拟定起点，维度与质量目标在首周结合实际模型和语料确认。

## 2026-11-30 · 将交付周期压缩到 2–3 周

按用户要求修订 PLAN.md，以单人全时投入估算，第 10 个工作日验收万条上板原型，第 15 个工作日验收十万条检索、RAG 接入、CPU 对照与可复现交付。保留核心数据通路、可配置并行度、量化精度和访存瓶颈分析，通过提前验证 MIG、复用固定样例和减少重复上板实验压缩排期。上述里程碑均为计划。

## 2026-11-30 · 生成首个可手算的整数检索样例

新增 host/day1_demo.py，运行 python host/day1_demo.py 已生成 sim/day1_fixture.json，包含一个查询、32 条 384 维合成 INT8 向量、逐行分数和 Top-10。仅前两个维度用于构造正负分和同分。实跑首项为行 0、16129 分，同为 15875 分的行 1 排在行 31 前。当前默认 Python 未安装 NumPy，本例使用标准库。真实 RAG 样例、FAISS 浮点核对和 MIG 重建仍待完成。

## 2026-11-30 · 核对 StoryCut 接口并导出首批真实缓存向量

用户提供 lnk-k/video-agent-lab。核查提交 4296d1e7b40d4f368c6f2a8a345f74e0c7972846 的 semantic_search_rows，语义支路用 BAAI/bge-small-zh-v1.5 对归一化向量做内积。T01-tools 的缓存实读为 41 × 512 个 float32；对接该模型按 512 维设计，32 条 INT8 向量占 16 KiB，10 万条为 51.2 MB（未计额外空间）。合成 384 维样例仍用于基础测试。

从缓存前 32 行导出 sim/storycut_day1.json，用第 33 行模拟查询，L2 归一化后按 127 缩放并舍入，计算逐行整数内积。实算第一名为行 31、9060 分。行号为缓存内偏移。自然语言查询编码、缓存与片段 ID 顺序核验、FAISS 校验和上板均待完成。后续真实查询须沿用原项目繁转简与查询指令，并在主机保留结果映射。

## 2026-11-30 · 单路有符号点积 RTL 通过 StoryCut 小库仿真

新增 rtl/dot_product.v，每个有效时钟输入一对 INT8，按行用 INT32 累加，最后一个有效乘积计入结果后清零。sim/tb_dot_product.sv 使用 sim/storycut_day1.json 的 32 × 512 个分量及整数参考，每行中间插入一个无效拍并置 last，验证暂停和行尾判断。首次展开因 timescale 不一致失败，统一为 1ns/1ps 后，运行 python sim/run_dot_product.py 通过 Vivado 2024.2 XSim，首测行 31 得 9060，全 32 行匹配。仅为行为仿真，尚未上板。

## 2026-11-30 · 点积接入流式 Top-10 并通过联合仿真

新增 rtl/stream_top10.v、rtl/dot_top10.v，按分数降序、同分按行号升序保留十项。行号随最后一个有效分量锁存，与分数对齐；最后一行分数产生后一拍更新排名。扩展原有仿真，运行 python sim/run_dot_product.py，在 Vivado 2024.2 XSim 中核对 StoryCut 全部 32 行和前十名的行号、顺序、分数，全部匹配。复位后接第二个三行全负分查询，验证短库、同分、末行入选、逐拍输入和清除旧排名。当前由 testbench 提供向量，BRAM 读取控制器和上板验证待做。

## 2026-11-30 · BRAM 自主扫描通过仿真与目标器件综合

新增 rtl/bram_search.v 和 sim/tb_bram_search.sv。原型固定 32 × 512 维 INT8，空闲时可分别写库与查询；start 后逐拍发同步读地址，随返回数据对齐行号及行尾，最终分数写入 Top-10 时置 done。运行 python sim/run_dot_product.py --bram，XSim 核对 StoryCut 全十项的行号、分数及顺序通过；不重装库，再写入全零测试查询，检查旧榜清除及同分排序通过。全零仅是 RTL 定向测试输入。

Vivado 2024.2 对 xc7a100tcsg324-1 执行 synth_design -mode out_of_context -top bram_search，成功。综合网表按 REF_NAME 匹配 RAMB* 得 query_reg 一项及 rows_reg_0 至 rows_reg_3 四项。尚未布局布线或上板。下一步接 UART，让 PC 驱动装载、查询和结果读回。

## 2026-11-30 · UART 小库完成 Nexys A7-100T 实板往返验收

新增串口收发、CRC-8 分帧及命令控制器、板级顶层和引脚约束、构建/下载 Tcl、Python 主机程序。样例固定 32×512 维 INT8，协议按 64 字节分块应答，确认块序号、CRC 与完整度后允许查询，保留 BRAM 库可再发查询。串口参数 115200 8N1，检索时钟 25 MHz。python sim/run_dot_product.py --uart 位级仿真通过，覆盖坏 CRC、越界、缺块以及重复查询。

Vivado 2024.2 完成 xc7a100tcsg324-1 布局布线，build/nexys_uart_search.bit 通过 JTAG 下载到 SRAM。路由后 WNS +8.161 ns、WHS +0.096 ns。为本机 Python 3.13 用户环境安装 pyserial 3.5。实板执行 py -3.13 host/uart_search.py --port COM7 完整装库查询，随后加 --reuse 复用原库，两次均输出 PASS: board Top-10，十项行号、顺序和分数与整数参考逐项相同，前三项为 (31,9060)、(29,7984)、(22,7859)。使用缓存向量作查询。DDR2 校准、独立读写与带宽实测仍待进行。

## 2026-11-30 · 用户复跑实板查询通过

用户提供 PowerShell 截图，显示在工程根目录执行 py -3.13 host/uart_search.py --port COM7 --reuse 后返回十组结果，首项 (31, 9060)、末项 (4, 7216)，脚本输出 PASS: board Top-10。确认用户端复用已装载的 BRAM 库查询成功。

## 2026-11-30 · DDR2 独立板测通过，实测顺序读 1113.32 MB/s

用随板 mig_a.prj 在 Vivado 2024.2 重建 MIG，scripts/build_ddr2_test.tcl 生成 build/ddr2_test.bit。布局布线后 WNS +1.460 ns、WHS +0.034 ns。通过 scripts/program_uart.tcl -tclargs ddr2_test.bit 将测试设计下载到 Nexys A7-100T。测试先按地址填充前 64 MiB，然后连续发起读取，按返回次序对比每个 128 位数据拍。

实板命令 py -3.13 host/ddr2_test.py --port COM7 读回 state=3 calibrated=1 bursts=4194304 errors=0 cycles=4520872。按 75 MHz 用户时钟计算，读阶段从开始发请求到最后一拍返回共 60.278 ms，67,108,864 字节的有效持续带宽为 1113.32 MB/s，不含写入和串口耗时。当前板上为独立 DDR2 测试程序。下一步让检索数据通路从 DDR2 读入 32 条 StoryCut 向量，与已有 BRAM 参考结果逐项比对。

## 2026-11-30 · 用户确认 DDR2 板测计数

用户截图显示通过 COM7 查询已完成的 DDR2 测试，返回 calibrated=1、bursts=4194304、errors=0、cycles=4520872，与上一条板测记录一致。此次命令读取已保存的计数，未重新触发内存扫描。

## 2026-11-30 · 拟定双人协作方案

PLAN.md 增加双人分工建议，维持第 10 天万条原型、第 15 天完整交付的目标。A 负责 DDR2、UART 板端与顶层集成，B 负责软件参考、计算和排序 RTL、主机与 RAG。沿用已通过的 UART/BRAM 小库和独立 DDR2 板测；下一项联合验收为 DDR2 版 32×512 StoryCut 结果与 BRAM 逐项一致，最终交叉复现；具体人选待团队确定。

## 2026-11-30 · DDR2 32×512 StoryCut 检索通过仿真与实板验收

通过 `rtl/ddr2/ddr2_scan.v` 与 `rtl/ddr2/ddr2_search.v` 将 MIG DDR2、UART 分帧协议（`uart_search_protocol`，75 MHz `ui_clk` 下 `TICKS=651`）和单路点积 Top-10（`dot_top10`）串通，将 32×512 INT8 向量库存入 DDR2，按 128 位突发读取并经片上 64 拍 BRAM 环形缓冲供数。

- **仿真**：运行 `python sim/run_dot_product.py --ddr2`（`sim/tb_ddr2_scan.sv`，含 MIG 读写反压与两次连续查询），Vivado 2024.2 XSim 输出 `PASS: DDR2 scan with backpressure`。
- **实现与时序**：`build/ddr2_search.bit`（由 `scripts/build_ddr2_test.tcl search` 构建）路由后时序报告 `build/ddr2_search_timing.rpt` 为 WNS `+1.013 ns`、WHS `+0.060 ns`，全部时序约束满足。
- **实板验收**：通过 `E:\Xilinx\Vivado\2024.2\bin\vivado.bat -mode batch -nojournal -nolog -source scripts/program_uart.tcl -tclargs ddr2_search.bit` 下载到 Nexys A7-100T。随后执行 `py -3.13 host/uart_search.py --port COM7` 完整装库并查询，以及 `py -3.13 host/uart_search.py --port COM7 --reuse` 复用 DDR2 中已装载向量库再次查询，两次均输出 `PASS: board Top-10`，返回 `[(31, 9060), (29, 7984), (22, 7859), (27, 7852), (24, 7837), (1, 7762), (21, 7669), (25, 7612), (0, 7257), (4, 7216)]`，与 BRAM 原型及整数参考逐项一致。

**下一步**　实现可配置并行度（4/8/16 路）多路 MAC 并接入 DDR2 扫描通路，扩展可变行数协议与板内性能计数器，向 1 万条向量上板原型及真实 StoryCut 查询/FAISS 基线推进。

## 2026-12-01 · 多路并行 MAC（4/8/16 路）通过仿真，16 路 DDR2 检索实板验收通过

新增参数化多路点积与流水线加法树 `rtl/dot_product_wide.v`（支持 `LANES` = 1/4/8/16，固定 4 级流水：有符号乘积寄存器 → 4 路分组求和 → 拍内总和 → 跨拍 INT32 累加）和封装 `rtl/dot_top10_wide.v`。升级 `rtl/ddr2/ddr2_scan.v` 与 `rtl/ddr2/ddr2_search.v`（默认 `LANES=16`，与 MIG 128 位/拍读宽 1:1 匹配），片上查询缓存改为 16 字节并行读取，保留 16 字节/拍 DDR2 写打包与 64 拍 BRAM 环形缓冲。`scripts/build_ddr2_test.tcl` 同步接入新模块并导出资源利用率报告。

- **仿真**：新增 `sim/tb_dot_wide.sv`，扩展 `sim/tb_ddr2_scan.sv` 与 `sim/run_dot_product.py`（`--wide`、`--ddr2`、`--lanes 4|8|16`）。在 Vivado 2024.2 XSim 中逐项通过：
  - 宽位 MAC（StoryCut 32×512 + 行内气泡 + INT8 极值 `-128×127` + 尾拍补零 + 短库全负分与同分排序）：4 路（41530 ns）、8 路（21050 ns）、16 路（10810 ns）均输出 `PASS`。
  - DDR2 扫描（含 MIG 读写反压与两次查询）：4 路（294630 ns）、8 路（294110 ns）、16 路（293700 ns）均输出 `PASS: DDR2 scan with backpressure`（旧单路版为 523670 ns）。
- **实现、时序与资源（`LANES=16`，`xc7a100tcsg324-1`）**：运行 `scripts/build_ddr2_test.tcl search` 生成 `build/ddr2_search.bit`、`build/ddr2_search_timing.rpt`、`build/ddr2_search_utilization.rpt`。路由后 WNS `+1.460 ns`、WHS `+0.035 ns`，全部约束满足；整板资源（含 MIG 与 UART）为 Slice LUTs 5818（9.18%）、Slice Registers 4298（3.39%）、Block RAM Tile 2（1.48%）、DSP 0（Vivado 默认将 8×8 乘法映射到 LUT；如需切换 DSP48E1 可加 `use_dsp` 属性）。
- **实板验收**：通过 `scripts/program_uart.tcl -tclargs ddr2_search.bit` 下载到 Nexys A7-100T，执行 `py -3.13 host/uart_search.py --port COM7` 与 `--reuse`，两次均输出 `PASS: board Top-10`，十项与 BRAM 及整数参考逐项一致。

**下一步**　扩展可变行数协议（面向 1 万至 10 万条向量）、提升串口装库速率并加入板内扫描/等待周期计数器，同时推进 StoryCut 真实查询、片段 ID 映射与 FAISS 对照。

## 2026-12-01 · 可变行数 v2 协议、板内计数器与 1 万条向量实板验收通过

升级 `rtl/ddr2/ddr2_scan.v` 支持动态行数 `num_rows`（1 至 131,072 条 512 维 INT8 向量，对应已验证的 64 MiB DDR2 区间）并新增硬件计数器 `scan_cycles`、`wait_cycles`、`read_bursts`。新增 `rtl/ddr2/ddr2_protocol.v` 实现 v2 串口协议（512 字节整行帧、32 位行号、CRC-8、`BEGIN_LOAD`/`WRITE_ROW`/`WRITE_QUERY`/`RUN`/`STATUS`、`N<10` 有效项数与计数器回传），在 `rtl/ddr2/ddr2_search.v` 中将串口波特率提升至 1,500,000 baud（75 MHz `ui_clk` 下 `TICKS=50`，0% 频偏）。新增主机客户端与压测脚本 `host/ddr2_search.py`。

- **仿真**：更新 `sim/tb_ddr2_scan.sv` 并新增 `sim/tb_ddr2_protocol.sv`，在 Vivado 2024.2 XSim 中分别运行 `python sim/run_dot_product.py --ddr2 --lanes 16`（覆盖 32 行、全零查询、3 行短库与计数器）与 `python sim/run_dot_product.py --ddr2-proto`（覆盖坏 CRC 拒绝、未就绪拒绝、越界拒绝、重传幂等、StoryCut Top-10、计数器与 `STATUS`，输出 `cyc=1619 wait=590 bursts=1024`），均通过。
- **实现与资源（`LANES=16`，1.5 Mbps，`xc7a100tcsg324-1`）**：`scripts/build_ddr2_test.tcl search` 生成 `build/ddr2_search.bit`。路由后 WNS `+1.460 ns`、WHS `+0.045 ns`，0 违例；整板资源 Slice LUTs 6245（9.85%）、Slice Registers 4711（3.72%）、Block RAM Tile 2.5（1.85%）、DSP 0。
- **32×512 StoryCut 实板测试（COM7，1.5 Mbps）**：`py -3.13 host/ddr2_search.py --port COM7` 耗时 0.524 s 装库，输出 `PASS: board Top-10 (StoryCut 32x512)`，板内 `scan=1128 cyc (0.015 ms)`、`wait=99 (8.8%)`、`bursts=1024`、有效带宽 `1089.4 MB/s`、`host_rtt=32.08 ms`。
- **10,000×512 万条原型实板验收（COM7，1.5 Mbps，合成 INT8 库 `seed=2026`）**：运行 `py -3.13 host/ddr2_search.py --port COM7 --rows 10000 --queries 100`：
  - 冷启动装库：10,000 条（5.12 MB）耗时 **160.00 s**（31.2 KB/s，受 Windows FTDI USB 默认 16 ms 延迟定时器限制，每行 ACK 约 16.0 ms）。
  - 正确性：**100/100** 次查询的 Top-10 行号、顺序和 INT32 分数与主机整数参考完全一致（零差异）。
  - 性能：板内扫描中位数 **4.599 ms**（~344,933 周期 @ 75 MHz，折合板内吞吐 217.4 QPS），平均等待周期占比 **7.2%**（~24,928 周期），平均有效检索带宽 **1113.2 MB/s**（与独立 DDR2 裸读带宽 1113.32 MB/s 基本持平，证明 16 路 MAC 已吃满 DDR2 读带宽）；主机端往返延迟 p50 **22.54 ms**、p95 **23.30 ms**、稳态 **44.3 QPS**。

**下一步**　推进 StoryCut 真实自然语言查询、片段 ID 映射与 NumPy/FAISS FP32/INT8 精度及 CPU 速度对照；并按需扩展至 10 万条库压测与多档并行度（4/8/16 路）板内对照。

## 2026-12-01 · 接入 StoryCut 真实 RAG 语料并完成 FP32/FAISS/INT16/FPGA-INT8 对照

下载 StoryCut 仓库（`lnk-k/video-agent-lab` 提交 `4296d1e7b40d4f368c6f2a8a345f74e0c7972846`）至 `bench/video-agent-lab-...`，为本机 Python 3.13 安装 `faiss-cpu 1.16.0`、`opencc-python-reimplemented 0.1.7`、`sentence-transformers 6.3.0`、`torch 2.15.0+cpu`。新增 `host/storycut_rag.py`，实现与原项目 `video_agent/semantic.py` 完全一致的预处理（`OpenCC("t2s")` + 查询指令 + `BAAI/bge-small-zh-v1.5` 固定版本 `7999e1d3`，512 维 L2 归一化）、`FpgaSemanticRetriever` 片段 ID/时间戳映射以及 FP32/FAISS/INT16/FPGA-INT8 评测。

在 Nexys A7-100T（COM7 @ 1.5 Mbps，`LANES=16`）上运行 `py -3.13 host/storycut_rag.py --port COM7 --query "中国空间站有什么后发优势？"`，实测结果如下：

- **硬件逐位正确性**：StoryCut `multisource_v1`（41 条真实视频字幕片段，34 条中文自然语言查询）在 FPGA 实板与软件 INT8 参考之间 **34/34 逐项完全一致**（零差异）。
- **量化精度与真实 RAG 召回率**：
  - 相对 FP32 的量化 Recall@10：**INT8（FPGA 实板）= `0.9794`**（超过 0.95 目标），INT16（软件）= `1.0000`。
  - 28 条带标注查询的真实 RAG 指标（`R@1 / R@5 / R@10 / MRR@10`）：
    - FP32（FAISS / NumPy）：`0.5357 / 0.9286 / 0.9643 / 0.7068`
    - INT16（软件）：`0.5357 / 0.9286 / 0.9643 / 0.7068`
    - **INT8（FPGA 实板）**：`0.5357 / 0.9286 / 0.9643 / 0.7051`（R@1/R@5/R@10 与 FP32 完全一致）。
- **端到端中文检索演示**：提问「中国空间站有什么后发优势？」，编码耗时 9.70 ms，FPGA 扫描耗时 **0.019 ms**（1448 周期，等待 9.0%，有效带宽 1087.3 MB/s），主机 RTT 21.81 ms；首位命中 `chunk_53da779ddce4e6c15ae61d2e`（`space-station.webm 109.5s–128.9s`，INT8=11623，余弦近似 0.721），第二位命中标注片段 `chunk_610dc13123529651c770e234`（`0.0s–18.4s`）。
- **CPU（FAISS）与 FPGA 速度对照与瓶颈分析**：
  - 41×512：FPGA 板内扫描 p50 `0.0191 ms` vs FAISS CPU p50 `0.0531 ms`（FPGA 主机 RTT `31.62 ms` 受 USB-UART 限制）。
  - 10,000×512：FAISS `IndexFlatIP` 1 线程 p50 **`0.888 ms`**（p95 `1.165 ms`，1097.5 QPS），4 线程 p50 `0.938 ms`；对比 FPGA 板内扫描 **`4.599 ms`**（1113.2 MB/s，Host RTT p50 `22.54 ms`）。原因明确：桌面 CPU 下 10k×512 FP32（20 MB）可驻留 L3 缓存（带宽 >100 GB/s），而 Nexys A7-100T 的 16 位 DDR2 物理读带宽上限约 1.11 GB/s，16 路 MAC 引擎已吃满 99.99% DDR2 带宽。

**下一步**　按需推进 10 万条库压测（优化批量装库合并应答以绕开 16 ms FTDI 延迟定时器）、4/8/16 路板上资源与等待周期实测对照，并整理最终评测报告与独立目录复现说明。

## 2026-12-01 · 批量流式装库、4/16 路实板对照与 10 万条向量实板验收通过

在 `rtl/ddr2/ddr2_protocol.v` 中新增流式批量写命令 `WRITE_BATCH`（cmd=6，每帧最多 64 行 = 32 KiB，在 UART 接收期间按 16 字节实时写入 DDR2、帧尾统一校验 CRC-8 并返回单次 ACK），更新 `host/ddr2_search.py`（加入查表 CRC-8 与 64 行批量发包）和 `scripts/build_ddr2_test.tcl`（支持传入 `LANES` 参数并输出带后缀的比特流与报告）。`sim/tb_ddr2_protocol.sv` 补齐 `WRITE_BATCH` 与坏 CRC 重传仿真并经 Vivado 2024.2 XSim 验证通过。

- **4 路 vs 16 路实板资源、时序与性能对照（10,000 × 512 INT8，Nexys A7-100T @ 75 MHz `ui_clk`）**：
  - `LANES=4`（`build/ddr2_search_L4.bit`）：WNS `+1.460 ns`、WHS `+0.030 ns`，LUT **5583（8.81%）**、FF **4543（3.58%）**、BRAM 2.5、DSP 0。装库 5.12 MB 耗时 **35.02 s（142.8 KB/s**，较旧版 31.2 KB/s 提速 4.58×，达 1.5 Mbps 理论线速 95%）；20/20 查询完全一致；板内扫描 **17.067 ms**（1,280,028 周期），DDR2 等待仅 **23 周期（0.0%）**，有效带宽 **300.0 MB/s**（严格处于计算受限区间）；Host RTT p50 `38.53 ms`。
  - `LANES=16`（`build/ddr2_search.bit`）：WNS `+1.460 ns`、WHS `+0.028 ns`，LUT **6428（10.14%，仅增 +845 LUT）**、FF **4787（3.78%）**、BRAM 2.5、DSP 0。板内扫描 **4.599 ms**（提速 3.71×），DDR2 等待 **7.2%**，有效带宽 **1113.2 MB/s**（进入访存受限区间并几乎 100% 饱和 DDR2 读带宽）。
- **100,000 × 512 十万条库实板验收（`LANES=16`，COM7 @ 1.5 Mbps，合成 INT8 库 `seed=2026`）**：运行 `py -3.13 host/ddr2_search.py --port COM7 --rows 100000 --queries 100`：
  - 冷启动装库：100,000 条（**51.20 MB**）耗时 **349.99 s（142.9 KB/s）**。
  - 正确性：**100/100** 次查询的 Top-10 行号、顺序和 INT32 分数与主机整数参考完全一致（累计读取 5.12 GB 零错误）。
  - 性能：板内扫描中位数 **45.989 ms**（~3,449,155 周期，与万条严格 10.00× 线性扩展，折合板内 21.7 QPS），平均等待占比 **7.2%**，平均有效检索带宽 **1113.3 MB/s**（达独立 DDR2 裸读带宽 1113.32 MB/s 的 100%）；Host RTT p50 **62.52 ms**、p95 **67.02 ms**、稳态 **16.5 QPS**。
- **同规模 100,000 × 512 FAISS CPU 对照**：`IndexFlatIP` 1 线程 p50 **13.698 ms**（p95 `15.371 ms`，71.8 QPS），4 线程 p50 **10.936 ms**（90.7 QPS），8 线程 p50 **8.802 ms**（113.3 QPS）。数据达 200 MB 溢出 L3 缓存后，CPU 与 FPGA 的差距从 1 万条时的 5.2× 收窄至 3.4×（对比 1T）。

**下一步**　整理最终架构、协议与评测交付文档（`bench/` 汇总报告与独立目录一键重建/复跑验证）。

## 2026-12-01 · 加分项：DSP48E1 vs LUT 实现对照与端到端带引用 RAG 演示

- **DSP48E1 vs LUT 实测对照（`LANES=16`，`xc7a100tcsg324-1`）**：为 `rtl/dot_product_wide.v`（并透传至 `dot_top10_wide.v`、`ddr2_scan.v`、`ddr2_search.v` 及 `scripts/build_ddr2_test.tcl`）新增 `USE_DSP` 参数与 `report_power` 输出。构建 `build/ddr2_search_L16_DSP.bit`（`LANES=16, USE_DSP=1`）：
  - 资源：精准映射 **16 个 DSP48E1（6.67%）**，整板 Slice LUTs 由 LUT 版的 6,428（10.14%）降至 **5,245（8.27%，减少 1,183 LUT）**，FF 由 4,787 降至 **4,331（减少 456 FF）**，甚至比 4 路 LUT 版（5,583 LUT）更省 LUT；BRAM 保持 2.5（1.85%）。
  - 时序与估算功耗：WNS `+1.460 ns`、WHS `+0.027 ns`（0 违例）；Vivado 无激励估算整片功耗 **1.117 W**（动态 1.009 W，静态 0.108 W；16 个 DSP 合计仅占 0.011 W，主要功耗来自 DDR2 I/O 0.527 W 与 MMCM/PLL 0.328 W）。
  - 实板验证：下载 `build/ddr2_search_L16_DSP.bit` 至 Nexys A7-100T，`py -3.13 host/ddr2_search.py --port COM7` 耗时 0.123 s 装库并通过 `PASS: board Top-10 (StoryCut 32x512)`（`scan=1126 cyc / 0.015 ms`，`eff_bw=1091.3 MB/s`）。
- **端到端带引用 RAG 问答模式**：在 `host/storycut_rag.py` 中新增 `--ask` 与 `--interactive` 模式（默认离线抽取式溯源回答，配置 `OPENAI_API_KEY` 时自动调用 OpenAI 兼容 LLM 生成带 `[1]..[3]` 引用编号的中文回答）。在 DSP48E1 实板上运行 `py -3.13 host/storycut_rag.py --port COM7 --ask "陈佩斯对喜剧艺术有什么看法？"`，41 条片段装库 0.158 s，端到端总耗时 **47.99 ms**（编码 13.44 ms + FPGA 扫描 0.019 ms / RTT 34.50 ms + 生成 0.05 ms），Top-3 均命中 `chen-peisi-commons.webm` 对应访谈片段并输出可溯源时间戳与 `preview_url`。

**下一步**　整理最终项目交付文档（`README.md` / 评测汇总与一键复现说明）。

## 2026-12-01 · 完成交付文档 README.md、.gitignore 与本地仓库提交

新增根目录 `README.md`（汇总系统架构、4/16 路 LUT 与 DSP48E1 资源/时序/功耗对照、1 万与 10 万条实板及 FAISS CPU 对照、StoryCut 真实语料精度表、UART v2 帧协议规范与一键复现命令）与 `.gitignore`（排除 Vivado 安装包、外部下载模型/语料缓存及临时文件）。准备完成首次 Git 提交并推送至远端仓库。








## 2026-12-01 · 交付进度核对

对照 PLAN.md、板测日志和 build 中的实现报告，已确认万条及十万条 LUT 版实板验收、StoryCut 精度评测和 DSP 交付版时序收敛。DSP 版已记录 32 行板测和真实问答演示，十万条压测记录对应 16 路 LUT 版。本次未重跑仿真或上板。D15 独立目录重建、重新装库并复跑演示尚未找到完整验收记录。远端 main 当前为 1a63fce，本地 main 多出入门与答辩指南提交 4266db8。


## 2026-12-01 · D15 独立目录全流程复现与 DSP48E1 版 10 万条实板验收通过

为完成 `PLAN.md` D15 验收并补齐 DSP48E1 交付版的 10 万条实板压测记录，从本地 `HEAD`（`4266db8`）通过 `git archive` 导出干净副本至独立临时目录 `C:\Users\22916\AppData\Local\Temp\fpga_d15_repro`，删除其中预构建的 `build/` 后按 `README.md` 流程完整复跑：

- **独立目录 RTL 仿真（Vivado 2024.2 XSim）**：依次运行 `sim/run_dot_product.py` 全部 5 项测试（`--wide --lanes 4`、`--wide --lanes 8`、`--wide --lanes 16`、`--ddr2 --lanes 16`、`--ddr2-proto`），全部 `PASS`（协议仿真 `cyc=1616, wait=587, bursts=1024`）。
- **独立目录比特流重建（`LANES=16, USE_DSP=1`）**：运行 `vivado.bat -mode batch -nojournal -nolog -source scripts/build_ddr2_test.tcl -tclargs search 16 1`，从零生成 MIG IP、综合、布局布线并产出 `ddr2_search_L16_DSP.bit`（3,825,896 B）。实现报告与主仓库完全一致：WNS **`+1.460 ns`**、WHS **`+0.027 ns`**（0 违例），Slice LUTs **5,245（8.27%）**、FF **4,331（3.42%）**、BRAM **2.5（1.85%）**、DSP48E1 **16（6.67%）**，无激励估算整片功耗 **1.117 W**（动态 1.009 W，静态 0.108 W）。
- **独立目录 JTAG 烧录与 32×512 校验**：运行 `scripts/program_uart.tcl -tclargs ddr2_search_L16_DSP.bit` 烧录新生成的比特流至 Nexys A7-100T（`End of startup status: HIGH`）；在 `COM7 @ 1.5 Mbps` 上运行 `host/ddr2_search.py --port COM7`，装库 0.121 s，`PASS: board Top-10 (StoryCut 32x512)`（`scan=1117 cyc / 0.015 ms`，`wait=88 / 7.9%`，`eff_bw=1100.1 MB/s`，`host_rtt=32.03 ms`）。
- **独立目录 StoryCut 真实语料评测与问答复跑**：将 `.gitignore` 排除的 `bench/models` 与 `evals/multisource_v1` 复制至独立目录后，运行 `host/storycut_rag.py --port COM7 --faiss-bench 0 --query "中国空间站有什么后发优势？"` 及 `--reuse --ask "陈佩斯对喜剧艺术有什么看法？"`（离线缓存模式 `HF_HUB_OFFLINE=1`）：
  - 34 条中文查询在 DSP48E1 实板与软件 INT8 参考之间 **34/34 逐项完全一致**，相对 FP32 的量化 Recall@10 为 **`0.9794`**，28 条标注查询 `R@1/R@5/R@10/MRR@10 = 0.5357 / 0.9286 / 0.9643 / 0.7051`。
  - 端到端带引用中文问答总耗时 **45.69 ms**（编码 10.88 ms + FPGA 扫描 0.019 ms / `1099.4 MB/s` / RTT 34.76 ms + 离线抽取生成 0.04 ms），Top-3 全部命中 `chen-peisi-commons.webm` 并输出时间戳与 `preview_url`。
- **DSP48E1 交付版 100,000 × 512 实板验收**：在独立目录运行 `host/ddr2_search.py --port COM7 --rows 100000 --queries 100`（合成 INT8 库 `seed=2026`，51.20 MB）：
  - 冷启动装库：**350.03 s（142.8 KB/s）**。
  - 正确性：**100/100** 次查询的 Top-10 行号、顺序和 INT32 分数与主机软件参考零差异（累计读取 5.12 GB 零错误）。
  - 性能：板内扫描中位数 **45.989 ms**（`~3,449,159 cyc`），平均等待占比 **7.2%**，平均有效检索带宽 **1113.3 MB/s**；Host RTT p50 **61.38 ms**、p95 **67.61 ms**、稳态 **16.3 QPS**。

至此，`PLAN.md` 中 D1–D15 全部开发与验收项均已实板闭环。
