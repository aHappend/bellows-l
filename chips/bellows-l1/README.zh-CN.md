# BELLOWS-L1（Gen-1 (v3.0)）

[简体中文](README.zh-CN.md) · [English](README.md) · [返回家族主页](../../README.zh-CN.md) · [**完整工程签核报告（`REPORT.pdf`）**](REPORT.pdf)

## 芯片概述

流式 LZ4 块解压引擎 · 64 KiB 环形历史窗口 SRAM、重叠游程高速复制状态机与 DDR4 突发 DMA。

本目录收录 `BELLOWS-L1` 的 **Vulcan 3.0 全壳物理硅片发布版**，已完成周期精确仿真、反向单比特故障注入检验、同口径 `AMD EPYC 7662` CPU 与 `NVIDIA Tesla V100` GPU 对照评测、Intel Arria 10 GX（`10AX115N3F40E2SG`）Quartus Prime 17.1 全壳四温度电压角静态时序闭合，以及物理板卡 PCIe Gen3x8 + DDR4-2133 硬件在环（`board_hil`）实测通过。

## 物理硅片签核指标摘要

| 签核维度 | 全壳实测结果 |
| :--- | :--- |
| **目标 FPGA 器件** | Intel Arria 10 GX `10AX115N3F40E2SG` |
| **平台外壳集成范围** | 完整 PCIe Gen3x8 + DDR4-2133 平台外壳（全片 95 个活动时钟域全部闭合） |
| **核心时钟签核（`100 MHz` 目标）** | **`133.71 MHz`**（`WNS +2.521 ns`，`WHS +0.015 ns`） |
| **PCIe / DDR4 接口时钟闭合** | PCIe `coreclkout`：**`279.02 MHz`** · DDR4 `usr_clk`：**`301.93 MHz`** |
| **含外壳整芯片资源占用** | `43,213 / 427,200 ( 10 % ) ALMs` · `1 / 1,518 ( < 1 % ) DSPs` · `235 / 2,713 ( 9 % ) M20K` |
| **物理板卡 HIL（`PCIe Gen3x8 + DDR4`）** | **实测通过**（`rpd_sha256: a2ae14636f86610b…`，`3` 轮确定性逐字节一致） |

## 目录文件说明

- [`REPORT.pdf`](REPORT.pdf) — 完整工程签核报告（体系结构、RTL 微架构、验证矩阵、四角静态时序、真机上板与同口径 CPU/GPU 基准测试）
- [`rtl/`](rtl/) — 可综合 SystemVerilog RTL 源码与时序约束文件（共 `10` 个文件）
- [`tests/`](tests/) — 自检测试平台、黄金参考模型与 CPU/GPU/上板评测脚本（共 `12` 个文件）
- [`evidence/`](evidence/) — 布局布线后静态时序（[`quartus-sta-summary.json`](evidence/quartus-sta-summary.json)）与真机上板实测（[`board-hil-summary.json`](evidence/board-hil-summary.json)）公开凭证
