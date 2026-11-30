# FPGA-Accelerated Vector Search Engine for RAG

基于 **Digilent Nexys A7-100T（Artix-7 `xc7a100tcsg324-1`）** 的高维向量检索硬件加速引擎，面向 **1 万至 10 万条 × 512 维 INT8** 向量库，采用板载 **128 MiB DDR2（MIG 7-Series）** + **可配置多路并行 MAC（4/8/16 路，支持 LUT 与 DSP48E1 切换）** + **片上流式 Top-10 排序器** + **1.5 Mbps 高速串口流式装库协议**，并完整接入真实中文 RAG 系统 [StoryCut (`lnk-k/video-agent-lab`)](https://github.com/lnk-k/video-agent-lab)。

---

## 1. 系统架构

```text
PC Host (Python)                                   Nexys A7-100T (xc7a100tcsg324-1, 75 MHz ui_clk)
┌──────────────────────────────┐                   ┌────────────────────────────────────────────────┐
│ StoryCut / BGE-small-zh-v1.5 │                   │  uart_phy (1.5 Mbps, TICKS=50, 0% err)         │
│  OpenCC(t2s) + L2 Norm       │  UART v2 Frames   │        │                                       │
│  INT8 Quant: round(127*x)    │ ◄───────────────► │  ddr2_protocol (WRITE_BATCH 64x512B, CRC-8)    │
│  Row ID -> Chunk/Time Map    │   (COM @ 1.5Mbps) │        │  num_rows (1..131,072), Counters      │
│  Grounded RAG / LLM Answer   │                   │        ▼                                       │
└──────────────────────────────┘                   │  ddr2_scan (128-bit MIG <-> 64-beat BRAM ring) │
                                                   │     │   ▲  16-byte parallel query banks (512B) │
                                                   │     ▼   │  scan_cycles / wait_cycles / bursts  │
                                                   │  MIG DDR2 ──► dot_product_wide (LANES=4/8/16)  │
                                                   │  (64 MiB      4-stage pipeline, LUT or DSP48E1 │
                                                   │   1.11 GB/s)         │                         │
                                                   │                      ▼                         │
                                                   │               stream_top10 (exact tie-break)   │
                                                   └────────────────────────────────────────────────┘
```

### 核心特性
- **精确检索语义**：穷举扫描全库 `N` 条 512 维 INT8 向量（`1 <= N <= 131,072`），INT32 精确累加内积，按分数降序、同分按较小 `row_id` 优先保留 Top-10（`N < 10` 时返回 `N` 项）。
- **可配置并行度与运算映射**：`dot_product_wide` 支持 `LANES = 1 / 4 / 8 / 16` 与 `USE_DSP = 0 (LUT) / 1 (DSP48E1)`，固定 4 级流水线（有符号乘积 → 4 路分组求和 → 拍内总和 → INT32 跨拍累加），在 75 MHz `ui_clk` 下 `LANES=16` 实现 128-bit/拍，与 MIG DDR2 接口 1:1 匹配。
- **高速流式装库协议（v2）**：1,500,000 baud（75 MHz / 50，0% 频偏），`WRITE_BATCH` 单帧 64 行（32 KiB）边收边写 DDR2 并统一 CRC-8 校验，装库速率达 **142.9 KB/s**（达 1.5 Mbps 理论线速 **95.3%**），支持失败按批重传与 `STATUS` 查询。
- **板内硬件性能计数器**：每次 `RUN` 自动回传 `scan_cycles`（总扫描周期）、`wait_cycles`（MAC 等待 DDR2 数据停顿周期）与 `read_bursts`（总 128-bit 突发读次数），精准量化访存瓶颈。

---

## 2. 实板评测汇总（Nexys A7-100T，Vivado 2024.2）

### 2.1 并行度与 DSP48E1 vs LUT 资源、时序与性能对照（10,000 × 512 INT8）

| 配置 | LUT (占比) | FF (占比) | BRAM | DSP48E1 | WNS | 板内扫描 | DDR2 等待 | 有效带宽 | 瓶颈定位 |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---|
| `LANES=4`, LUT | 5,583 (8.81%) | 4,543 (3.58%) | 2.5 | 0 | +1.460 ns | 17.067 ms | **0.0%** (23 cyc) | 300.0 MB/s | **计算受限** |
| `LANES=16`, LUT | 6,428 (10.14%) | 4,787 (3.78%) | 2.5 | 0 | +1.460 ns | **4.599 ms** | **7.2%** | **1,113.2 MB/s** | **访存受限** |
| **`LANES=16`, DSP48E1** | **5,245 (8.27%)** | **4,331 (3.42%)** | 2.5 | **16 (6.67%)** | **+1.460 ns** | **4.599 ms** | **7.2%** | **1,113.2 MB/s** | **访存受限（省 1,183 LUT）** |

> 估算整片功耗（Vivado 无激励报告，`LANES=16, USE_DSP=1`）：**1.117 W**（动态 1.009 W，静态 0.108 W；16 个 DSP48E1 仅占 0.011 W，主要功耗为 DDR2 I/O 0.527 W 与 MMCM/PLL 0.328 W）。

### 2.2 规模扩展（1 万 vs 10 万条 × 512 维）与 FAISS CPU 对照

| 规模 | 平台 / 配置 | 正确性 | 冷启动装库 | 扫描 / 检索 p50 | p95 | QPS | 有效带宽 / 备注 |
|---|---|---|---:|---:|---:|---:|---|
| **10,000 × 512** | **FPGA `LANES=16`（板内）** | **100/100 零差异** | 35.0 s (142.8 KB/s) | **4.599 ms** | 4.599 ms | 217.4 (板内) | **1,113.2 MB/s**（wait 7.2%） |
| 10,000 × 512 | FPGA `LANES=16`（主机 RTT） | 100/100 零差异 | 同上 | 22.54 ms | 23.30 ms | 44.3 | 含 USB-UART 往返 |
| 10,000 × 512 | FAISS CPU `IndexFlatIP` (1T / 4T) | FP32 基线 | — | 0.888 / 0.938 ms | 1.165 / 1.191 ms | 1097.5 / 1033.2 | 20 MB 驻留桌面 L3 缓存 |
| **100,000 × 512** | **FPGA `LANES=16`（板内）** | **100/100 零差异** | 349.99 s (142.9 KB/s) | **45.989 ms** | 45.989 ms | 21.7 (板内) | **1,113.3 MB/s**（100% 饱和 DDR2） |
| 100,000 × 512 | FPGA `LANES=16`（主机 RTT） | 100/100 零差异 | 同上 | 62.52 ms | 67.02 ms | 16.5 | 累计读 5.12 GB 零错 |
| 100,000 × 512 | FAISS CPU `IndexFlatIP` (1T / 4T / 8T) | FP32 基线 | — | 13.698 / 10.936 / 8.802 ms | 15.371 / 12.013 / 9.942 ms | 71.8 / 90.7 / 113.3 | 200 MB 溢出 L3，差距收窄至 3.4× |

> 独立 DDR2 裸读带宽实测（`ddr2_test.bit`，64 MiB 顺序读）：**1,113.32 MB/s**（`errors=0`）。16 路检索引擎在 10 万条库上实现了 **1,113.3 MB/s** 的端到端有效检索带宽，证明已 100% 吃满 Nexys A7-100T 板载 16-bit DDR2 物理瓶颈。

### 2.3 StoryCut 真实中文 RAG 语料精度对照（`multisource_v1`，41 片段 / 34 查询 / 28 标注）

| 方案 | 硬件一致性 (vs SW INT8) | 量化 Recall@10 (vs FP32) | R@1 | R@5 | R@10 | MRR@10 |
|---|---:|---:|---:|---:|---:|---:|
| FP32 (FAISS / NumPy) | — | 1.0000 | 0.5357 | 0.9286 | 0.9643 | 0.7068 |
| INT16 (软件 INT64 累加) | — | 1.0000 | 0.5357 | 0.9286 | 0.9643 | 0.7068 |
| **INT8 (Nexys A7 FPGA 实板)** | **34 / 34 (100%)** | **0.9794**（> 0.95 目标） | **0.5357** | **0.9286** | **0.9643** | **0.7051** |

---

## 3. 目录结构

```text
rtl/
  dot_product_wide.v     # 参数化多路 MAC（LANES=1/4/8/16，USE_DSP=0/1）
  dot_top10_wide.v       # 多路 MAC + 流式 Top-10 封装
  stream_top10.v         # 片上流式 Top-10 排序器（降序 + 同分小 ID 优先）
  uart_phy.v             # 参数化 8N1 串口收发 PHY
  ddr2/
    ddr2_search.v        # Nexys A7-100T DDR2 检索顶层（MMCM + XADC + MIG + v2 协议）
    ddr2_scan.v          # 可变行数 DDR2 突发读写、64 拍 BRAM 环形缓冲与性能计数器
    ddr2_protocol.v      # v2 串口协议（WRITE_BATCH 64 行流式写入 + CRC-8 + STATUS）
    ddr2_test.v          # 独立 64 MiB DDR2 写读与带宽测试工程
    mig_a.prj            # MT47H64M16HR-25E MIG 配置文件
  bram_search.v / dot_product.v / dot_top10.v / uart_search.v / nexys_uart_search.v  # 早期 BRAM 原型
sim/
  run_dot_product.py     # XSim 一键仿真入口（--wide / --ddr2 / --ddr2-proto / --bram / --uart）
  tb_dot_wide.sv         # 4/8/16 路 MAC 仿真（StoryCut + 气泡 + 极值 + 尾拍补零 + 短库负分）
  tb_ddr2_scan.sv        # DDR2 反压与可变行数/计数器仿真
  tb_ddr2_protocol.sv    # v2 串口协议与 WRITE_BATCH / 坏 CRC 重传位级仿真
  storycut_day1.json     # 32x512 StoryCut 整数参考样例
host/
  ddr2_search.py         # v2 主机客户端与 1 万 / 10 万条实板压测工具
  storycut_rag.py        # StoryCut 真实 RAG FPGA 适配器、FP32/INT16/INT8 评测与交互问答
  ddr2_test.py / uart_search.py / day1_demo.py
scripts/
  build_ddr2_test.tcl    # Vivado 2024.2 一键综合/实现/导出报告脚本
  program_uart.tcl       # Vivado JTAG 一键烧录脚本
constraints/
  ddr2_test.xdc / nexys_uart.xdc
build/
  ddr2_search_L16_DSP.bit  # 推荐交付比特流（16 路 DSP48E1，1.5 Mbps，最高 131,072 条）
  ddr2_search.bit          # 16 路 LUT 对照版
  ddr2_search_L4.bit       # 4 路 LUT 对照版
  *_timing.rpt / *_utilization.rpt / *_power.rpt
```

---

## 4. 一键复现指南（Windows + Vivado 2024.2 + Python 3.13）

### 4.1 RTL 仿真（Vivado XSim）
```powershell
python sim/run_dot_product.py --wide --lanes 4
python sim/run_dot_product.py --wide --lanes 8
python sim/run_dot_product.py --wide --lanes 16
python sim/run_dot_product.py --ddr2 --lanes 16
python sim/run_dot_product.py --ddr2-proto
```

### 4.2 重建 Bitstream 与 JTAG 烧录
```powershell
# 构建推荐交付版（LANES=16, USE_DSP=1）
E:\Xilinx\Vivado\2024.2\bin\vivado.bat -mode batch -nojournal -nolog -source scripts/build_ddr2_test.tcl -tclargs search 16 1

# 烧录到 Nexys A7-100T
E:\Xilinx\Vivado\2024.2\bin\vivado.bat -mode batch -nojournal -nolog -source scripts/program_uart.tcl -tclargs ddr2_search_L16_DSP.bit
```

### 4.3 实板检索与压测（将 `COM7` 替换为本机串口号）
```powershell
# 1. StoryCut 32x512 快速硬件校验
py -3.13 host/ddr2_search.py --port COM7

# 2. 10,000 x 512 / 100,000 x 512 大规模实板验收（100 次查询逐项核对）
py -3.13 host/ddr2_search.py --port COM7 --rows 10000 --queries 100
py -3.13 host/ddr2_search.py --port COM7 --rows 100000 --queries 100

# 3. 真实 StoryCut RAG 评测（FP32/FAISS/INT16/FPGA-INT8 召回率 + 中文检索演示）
py -3.13 host/storycut_rag.py --port COM7 --query "中国空间站有什么后发优势？"

# 4. 交互式带引用中文问答演示（可选设置 OPENAI_API_KEY 接入 LLM，未设置则离线抽取式溯源回答）
py -3.13 host/storycut_rag.py --port COM7 --reuse --interactive
```

---

## 5. UART v2 帧协议简表（1,500,000 baud，8N1，CRC-8/ATM `0x07`）

- **请求帧**：`0xA5 | cmd(1B) | arg(4B LE) | payload(N B) | crc8(1B)`
  - `1 BEGIN_LOAD`：`arg = target_rows`（`1..131072`），`payload = 0 B`
  - `2 WRITE_ROW`：`arg = row_id`，`payload = 512 B`
  - `3 WRITE_QUERY`：`arg = 0`，`payload = 512 B`
  - `4 RUN`：`arg = 0`，`payload = 0 B`
  - `5 STATUS`：`arg = 0`，`payload = 0 B`
  - `6 WRITE_BATCH`：`arg = (count << 17) | start_row`（`count = 1..64`），`payload = count * 512 B`
- **响应帧**：`0x5A | cmd(1B) | arg(4B LE) | status(1B) | payload | crc8(1B)`
  - `status`：`0=OK`，`1=BAD_CRC`，`2=BAD_ARG`，`3=NOT_READY`，`4=UNKNOWN_CMD`
  - `RUN (status=0)` 返回 93 字节：`valid_count(1B)` + `10 × (row_id: uint32, score: int32)`(80B) + `scan_cycles(4B)` + `wait_cycles(4B)` + `read_bursts(4B)`。

完整开发历程与逐项实测记录见 [PROJECT_LOG.md](PROJECT_LOG.md)。
