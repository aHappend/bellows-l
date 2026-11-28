<div align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="brand/logo-dark.svg">
    <img src="brand/logo.svg" width="420" alt="Vulcan">
  </picture>
  <h1>Bellows-L · 无损流式压缩与 KV 位平面编码芯片家族</h1>
  <p><strong>可综合 100 MHz+ LZ4 高速解压、全双工哈希匹配压缩与大模型 KV 位平面无损编码 · Intel Arria 10 GX 真机闭环验证</strong></p>
  <p>
    <img src="https://img.shields.io/badge/目标器件-Intel_Arria_10_GX_(10AX115N3F40E2SG)-0f766e?style=flat-square" alt="FPGA">
    <img src="https://img.shields.io/badge/全壳时序签核-四温度角_100_MHz%2B_闭合-0f766e?style=flat-square" alt="STA">
    <img src="https://img.shields.io/badge/物理板卡_HIL-PCIe_Gen3x8_%2B_DDR4-1d4ed8?style=flat-square" alt="HIL">
    <img src="https://img.shields.io/badge/异构对标-同口径_EPYC_CPU_与_V100_GPU-334155?style=flat-square" alt="Benchmarks">
    <img src="https://img.shields.io/badge/开源协议-MIT-64748b?style=flat-square" alt="License">
  </p>
  <p>
    <a href="https://github.com/aHappend/vulcan-showcase"><strong>Vulcan 总览</strong></a> · <a href="https://github.com/aHappend/anvil-q">Anvil-Q (LLM)</a> · <a href="https://github.com/aHappend/anvil-e">Anvil-E (编码器)</a> · <a href="https://github.com/aHappend/anvil-en">Anvil-EN (Gemma)</a> · <a href="https://github.com/aHappend/anvil-d">Anvil-D (MLA/MoE)</a> · <a href="https://github.com/aHappend/anvil-qn">Anvil-QN (Qwen3)</a> · <a href="https://github.com/aHappend/bellows-l">Bellows-L</a> · <a href="https://github.com/aHappend/bellows-n">Bellows-N</a> · <a href="https://github.com/aHappend/billet-f">Billet-F</a> · <a href="https://github.com/aHappend/billet-t">Billet-T</a> · <a href="https://github.com/aHappend/crucible-g">Crucible-G</a> · <a href="https://github.com/aHappend/furnace-x">Furnace-X</a> · <a href="https://github.com/aHappend/hammer-v">Hammer-V</a> · <a href="https://github.com/aHappend/rivet-a">Rivet-A</a> · <a href="https://github.com/aHappend/rivet-h">Rivet-H</a> · <a href="https://github.com/aHappend/swage-s">Swage-S</a> · <a href="https://github.com/aHappend/sable">SABLE</a> · <a href="README.md"><strong>English</strong></a>
  </p>
</div>

---

**Bellows-L** 是 Vulcan 芯片舰队的无损数据压缩产品线，涵盖高速 LZ4 块解压芯片（`BELLOWS-L1`）、片上哈希全双工压缩/解压芯片（`BELLOWS-L2`）以及大模型 KV-Cache 在线 BF16/FP16 指数位平面无损压缩芯片（`BELLOWS-K1`），均已完成全壳静态时序签核与物理上板实测。

## Vulcan 3.0 全壳物理硅片签核总表

`chips/` 目录下的芯片均在 **完整 Intel Arria 10 GX PCIe Gen3x8 + DDR4-2133 平台外壳**（`10AX115N3F40E2SG`，Quartus Prime Standard `17.1.0`）内完成布局布线与四角静态时序闭合，并通过物理板卡真机上板逐字节验证（`board_hil`）及同口径 `AMD EPYC 7662` CPU 与 `NVIDIA Tesla V100` GPU 基准测试。

| 代际 | 芯片代号 | 微架构与工程验证范围 | 全壳四角静态时序（STA） | 含外壳整芯片资源占用 | 物理板卡上板（HIL） | 公开工程交付物 |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| **Gen-1 (v3.0)** | [**BELLOWS-L1**](chips/bellows-l1/README.zh-CN.md) | 流式 LZ4 块解压引擎 · 64 KiB 环形历史窗口 SRAM、重叠游程高速复制状态机与 DDR4 突发 DMA | **`133.71 MHz`**（`WNS +2.521 ns`）<br><sub>PCIe `279.02` · DDR4 `301.93 MHz`</sub> | `43,213 ALMs (10 %)`<br><sub>`1 DSPs` · `235 M20K`</sub> | **实测通过**<br><sub>PCIe Gen3x8 + DDR4</sub> | [**`REPORT.pdf`**](chips/bellows-l1/REPORT.pdf) · [RTL](chips/bellows-l1/rtl/) · [凭证](chips/bellows-l1/evidence/) |
| **Gen-2 (v3.0)** | [**BELLOWS-L2**](chips/bellows-l2/README.zh-CN.md) | 全双工 LZ4 硬件压缩与解压引擎 · 片上哈希最长匹配查找器、字面量缓冲与序列发射器 | **`112.70 MHz`**（`WNS +1.127 ns`）<br><sub>PCIe `275.03` · DDR4 `297.53 MHz`</sub> | `46,320 ALMs (11 %)`<br><sub>`1 DSPs` · `345 M20K`</sub> | **实测通过**<br><sub>PCIe Gen3x8 + DDR4</sub> | [**`REPORT.pdf`**](chips/bellows-l2/REPORT.pdf) · [RTL](chips/bellows-l2/rtl/) · [凭证](chips/bellows-l2/evidence/) |
| **Branch-K (v3.0)** | [**BELLOWS-K1**](chips/bellows-k1/README.zh-CN.md) | 面向大模型 KV-Cache 的在线 BF16/FP16 指数位平面无损压缩与解压芯片 · 分组共享指数紧凑打包与 512-bit DDR4 突发 DMA | **`121.07 MHz`**（`WNS +1.740 ns`）<br><sub>PCIe `274.20` · DDR4 `275.63 MHz`</sub> | `50,675 ALMs (12 %)`<br><sub>`1 DSPs` · `243 M20K`</sub> | **实测通过**<br><sub>PCIe Gen3x8 + DDR4</sub> | [**`REPORT.pdf`**](chips/bellows-k1/REPORT.pdf) · [RTL](chips/bellows-k1/rtl/) · [凭证](chips/bellows-k1/evidence/) |

## 工程签核报告图文预览

### BELLOWS-L1 · Vulcan 3.0 工程签核报告图文预览（[`chips/bellows-l1/REPORT.pdf`](chips/bellows-l1/REPORT.pdf)）
<table>
  <tr>
    <td align="center" width="33%"><a href="chips/bellows-l1/REPORT.pdf"><img src="chips/bellows-l1/report_preview/page-1.png" width="100%" alt="BELLOWS-L1 第 1 页"></a><br><sub><strong>第 1 页 · 芯片定位与微架构总览</strong></sub></td>
    <td align="center" width="33%"><a href="chips/bellows-l1/REPORT.pdf"><img src="chips/bellows-l1/report_preview/page-2.png" width="100%" alt="BELLOWS-L1 第 2 页"></a><br><sub><strong>第 2 页 · 数据通路设计与验证矩阵</strong></sub></td>
    <td align="center" width="33%"><a href="chips/bellows-l1/REPORT.pdf"><img src="chips/bellows-l1/report_preview/page-3.png" width="100%" alt="BELLOWS-L1 第 3 页"></a><br><sub><strong>第 3 页 · 全壳时序、上板实测与基准对比</strong></sub></td>
  </tr>
</table>

### BELLOWS-L2 · Vulcan 3.0 工程签核报告图文预览（[`chips/bellows-l2/REPORT.pdf`](chips/bellows-l2/REPORT.pdf)）
<table>
  <tr>
    <td align="center" width="33%"><a href="chips/bellows-l2/REPORT.pdf"><img src="chips/bellows-l2/report_preview/page-1.png" width="100%" alt="BELLOWS-L2 第 1 页"></a><br><sub><strong>第 1 页 · 芯片定位与微架构总览</strong></sub></td>
    <td align="center" width="33%"><a href="chips/bellows-l2/REPORT.pdf"><img src="chips/bellows-l2/report_preview/page-2.png" width="100%" alt="BELLOWS-L2 第 2 页"></a><br><sub><strong>第 2 页 · 数据通路设计与验证矩阵</strong></sub></td>
    <td align="center" width="33%"><a href="chips/bellows-l2/REPORT.pdf"><img src="chips/bellows-l2/report_preview/page-3.png" width="100%" alt="BELLOWS-L2 第 3 页"></a><br><sub><strong>第 3 页 · 全壳时序、上板实测与基准对比</strong></sub></td>
  </tr>
</table>

### BELLOWS-K1 · Vulcan 3.0 工程签核报告图文预览（[`chips/bellows-k1/REPORT.pdf`](chips/bellows-k1/REPORT.pdf)）
<table>
  <tr>
    <td align="center" width="33%"><a href="chips/bellows-k1/REPORT.pdf"><img src="chips/bellows-k1/report_preview/page-1.png" width="100%" alt="BELLOWS-K1 第 1 页"></a><br><sub><strong>第 1 页 · 芯片定位与微架构总览</strong></sub></td>
    <td align="center" width="33%"><a href="chips/bellows-k1/REPORT.pdf"><img src="chips/bellows-k1/report_preview/page-2.png" width="100%" alt="BELLOWS-K1 第 2 页"></a><br><sub><strong>第 2 页 · 数据通路设计与验证矩阵</strong></sub></td>
    <td align="center" width="33%"><a href="chips/bellows-k1/REPORT.pdf"><img src="chips/bellows-k1/report_preview/page-3.png" width="100%" alt="BELLOWS-K1 第 3 页"></a><br><sub><strong>第 3 页 · 全壳时序、上板实测与基准对比</strong></sub></td>
  </tr>
</table>

## 仓库目录结构

```text
bellows-l/
├── README.md               # 正式英文技术文档
├── README.zh-CN.md         # 正式简体中文技术文档
├── brand/                  # 浅色/深色自适应矢量品牌标识
├── chips/
│   ├── bellows-l1/             # BELLOWS-L1（RTL、测试、STA/HIL 凭证与工程报告）
│   ├── bellows-l2/             # BELLOWS-L2（RTL、测试、STA/HIL 凭证与工程报告）
│   ├── bellows-k1/             # BELLOWS-K1（RTL、测试、STA/HIL 凭证与工程报告）
├── archive-v2/             # 3.0 之前历史探索版本归档
└── LICENSE                 # MIT 开源协议
```

---
<p align="center"><sub>作者：<strong>郭苏峰（Sufeng Guo）</strong> · <a href="https://github.com/aHappend/vulcan-showcase">Vulcan 硅片成果总览</a> · <a href="LICENSE">MIT 开源协议</a></sub></p>
