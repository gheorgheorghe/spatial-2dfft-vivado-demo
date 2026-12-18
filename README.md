# Vivado Streaming 2D Spatial FFT Demo (Quarter-Wavelength Phased Array)

A self-contained, **board-independent** Vivado 2024.2 IP Integrator design and verification suite that transforms raw 2D complex IQ snapshots from a quarter-wavelength ($d = \lambda/4$) planar phased array into a real-time angular power heatmap in direction-cosine $(u, v)$ space.

**Live Interactive Verification Report (GitHub Pages):**  
https://gheorgheorghe.github.io/spatial-2dfft-vivado-demo/reports/vivado_2dfft_verification.html

> **No specific FPGA board or physical hardware is required.**  
> The entire 5-stage pipeline is pure programmable logic (two Xilinx `xfft:9.1` IP cores + three synthesizable Verilog-2001 AXI4-Stream RTL modules) with zero board-preset or Processing System dependencies. The build script automatically selects any installed Xilinx part on your machine—or lets you target your own FPGA part directly—and closes out-of-context routed timing at **250 MHz** (`0` Critical Warnings).

---

## Vivado Block Design (`spatial_2dfft_bd`)

![Vivado 2024.2 Block Design](reports/vivado_bd_screenshot.png)

*(Vector PDF version also included at [`reports/spatial_2dfft_bd.pdf`](reports/spatial_2dfft_bd.pdf).)*

### 5-Stage Streaming Pipeline
1. **`s_axis_iq` + `win_en`** — Raw unwindowed 32-bit AXI4-Stream complex baseband input (`[31:16]` = signed Q1.15 Q, `[15:0]` = signed Q1.15 I), streamed row-major across a $64 \times 64$ frame ($16 \times 16$ active array).
2. **`hann_win_0` (`rtl/axis_hann_window_64x64.v`)** — 2-stage pipelined separable 2D Hann window (`16`-entry Q0.15 LUT + DSP48 scaling) with hardware zero-padding outside the $16 \times 16$ active aperture and a live `win_en` bypass control (`+2` cycles latency, `0` extra BRAMs).
3. **`xfft_row` (`xilinx.com:ip:xfft:9.1`)** — 64-point Pipelined Streaming forward FFT, 16-bit fixed-point with convergent rounding, scaled `/8` (`SCALE_SCH = 01_01_01`, `FWD_INV = 1`, config word `0x2B`).
4. **`transpose_0` (`rtl/axis_transpose_64x64.v`)** — Double-buffered (ping-pong) $8192 \times 32$ simple dual-port BRAM matrix transpose converting row-major output to column-major vectors with full AXI4-Stream backpressure support.
5. **`xfft_col` (`xilinx.com:ip:xfft:9.1`)** — Second 64-point Pipelined Streaming forward FFT (`/8` scaled, `/64` total).
6. **`mag2_pwr_0` (`rtl/axis_mag2_power.v`)** — 2-stage DSP48-friendly pipelined power detector computing unsigned 32-bit $P = I^2 + Q^2$, asserting `TLAST` on bin 4095 of each $64 \times 64$ heatmap frame.

### Note on Quarter-Wavelength ($\lambda/4$) Spacing
With $d = \lambda/4$, the 2D spatial FFT spans $u, v \in [-2, +2]$, whereas real propagating plane waves occupy only the **visible-sky unit circle** $u^2 + v^2 \le 1$ (about 20% of the FFT grid area). The interactive verification report overlays this unit circle onto the $(u, v)$ heatmap to separate real incident angles from the outer evanescent region.

---

## Vivado `xsim` AXI4-Stream Handshake Waveform

![Vivado xsim Waveform](reports/xsim_waveform_handshake.png)

A curated Vivado waveform configuration ([`sim/tb_spatial_2dfft.wcfg`](sim/tb_spatial_2dfft.wcfg)) is bundled and automatically added to `sim_1`. The capture above is zoomed to the Frame 0 completion boundary (`89,305 ns`), showing `hann_win_0`'s 2-cycle pipeline tapering raw IQ, concurrent ping-pong read/write banks in `transpose_0`, lossless holding under periodic 1-in-17 `m_axis_pwr_tready` backpressure stalls, exact beat-4095 `m_axis_pwr_tlast`, and zero overflows (`row_ovflo = col_ovflo = 0`).

---

## How to Run & Simulate on Your Machine (No Board Required)

Pre-generated raw IQ stimulus vectors (`sim/stim_s0.hex` through `sim/stim_s3.hex`, including a 5-drone swarm) and golden references (`sim/golden_reference.json`) are already bundled, so **you only need Vivado to build, simulate, and route** (Python + NumPy is only needed if you want to edit target angles or regenerate the HTML comparison report).

### Step 1 — Source Vivado (Linux)
```bash
# Adjust path to match your Vivado install (tested on 2024.2; compatible with 2022.x–2024.x)
source /tools/Xilinx/Vivado/2024.2/settings64.sh
cd spatial-2dfft-vivado-demo   # (or blitz_vivado_2dfft_demo if unzipped)
```

### Step 2 — Run Build, `xsim`, Synthesis & Routed `impl_1`

**Fast simulation-only run (~30 seconds, skips synthesis/implementation):**
```bash
vivado -mode batch -source scripts/build_vivado_bd.tcl -tclargs auto sim_only
```

**Full build + `xsim` + `synth_1` + routed `impl_1` @ 250 MHz (~3–4 minutes):**
```bash
vivado -mode batch -source scripts/build_vivado_bd.tcl
```

**Target your specific FPGA part (optional):**
```bash
# Replace with any part installed in your Vivado (e.g., RFSoC, Artix-7, Kintex-7, Zynq UltraScale+)
vivado -mode batch -source scripts/build_vivado_bd.tcl -tclargs xczu28dr-ffvg1517-2-e
```

During `xsim`, the testbench (`sim/tb_spatial_2dfft.sv`) streams all 3 raw IQ scenarios back-to-back with `win_en = 1` under periodic downstream `m_axis_pwr_tready` backpressure, checks both `row_ovflo` and `col_ovflo`, and prints:
```text
SIMULATION SUMMARY:
  Frames captured : 4 / 4
  Frame TLAST OK  : 4 / 4
  Row FFT ovflo   : 0
  Col FFT ovflo   : 0
PASS: All 4 2D FFT frames completed with zero overflow.
```

### Step 3 — Inspect the Block Design & Waveforms in Vivado GUI (Optional)
After Step 2 creates the project, open it in Vivado GUI:
```bash
vivado vivado/spatial_2dfft_demo/spatial_2dfft_demo.xpr &
```
- **View Block Design:** Flow Navigator → *IP Integrator → Open Block Design* (`spatial_2dfft_bd.bd`).
- **Interactive Waveforms:** Flow Navigator → *Simulation → Run Simulation → Run Behavioral Simulation* (`sim/tb_spatial_2dfft.wcfg` is pre-registered in `sim_1` with grouped AXI4-Stream, Hann window & transpose signals).

### Step 4 — Compare Vivado `xsim` Output vs. Python Golden Model (Optional)
If Python 3 + NumPy is installed, cross-check the fresh `sim/sim_out_s*.hex` outputs against floating-point `numpy.fft.fft2` and rebuild the interactive report:
```bash
python3 scripts/verify_and_report.py
```
To modify target angles, SNR, or add emitters, edit `SCENARIOS` in `scripts/generate_vectors.py`, run `python3 scripts/generate_vectors.py`, and re-run Step 2.

*(You can also open the [live hosted HTML report](https://gheorgheorghe.github.io/spatial-2dfft-vivado-demo/reports/vivado_2dfft_verification.html) or local [`reports/vivado_2dfft_verification.html`](reports/vivado_2dfft_verification.html) directly in any browser right now.)*

---

## Verified Results (Vivado 2024.2 on `xczu1cg-sbva484-1-e`)

### Board-Agnostic Simulation & Routed Implementation (`spatial_2dfft_bd`)

| Metric | Verified Result |
|---|---|
| **`xsim` Frames / `TLAST` / Overflows** | `4/4` captured · `4/4` `TLAST` OK · `0` overflows · `0` Critical Warnings |
| **Peak Bin Accuracy (All 4 Scenarios)** | **Exact 0-bin match** vs. floating-point NumPy `fft2` (incl. 5-drone swarm) |
| **Fixed-Point Magnitude SQNR / NRMSE** | `64.6 – 66.7 dB` SQNR (`0.0048 – 0.0079%` NRMSE) with on-FPGA 2D Hann window |
| **Routed CLB LUTs / Flip-Flops (`impl_1`)** | `3,254` (`8.69%`) / `5,881` (`7.85%`) |
| **Routed Block RAM / DSP48E2 (`impl_1`)** | `8.5` BRAM Tiles (`7.87%`) / `17` DSP48E2 (`7.87%`) |
| **Routed Timing @ 250 MHz (`impl_1`)** | Setup `WNS = +0.595 ns` · Hold `WHS = +0.019 ns` (`0` failing endpoints, `~294 MHz` routed $F_{\max}$) |

### Optional Real-Silicon Hardware-in-the-Loop Verification (Avnet ZUBoard 1CG)

While `spatial_2dfft_bd` remains completely board-independent, we also wrapped the **exact untouched 5-stage RTL + `xfft:9.1` pipeline** in a separate JTAG-to-AXI + BRAM hardware-in-the-loop bitstream on an **Avnet ZUBoard 1CG (`xczu1cg-sbva484-1-e`)** running live at **250 MHz** (`WNS = +0.249 ns`, `WHS = +0.010 ns`):

| Live Silicon Metric (250 MHz) | Measured on `xczu1cg-sbva484-1-e` |
|---|---|
| **Real Silicon vs. Vivado `xsim` Parity** | **`16,384 / 16,384` bins exact bit-for-bit match** (`0` mismatches across all 4 raw-IQ scenarios incl. 5-drone swarm) |
| **Hardware Overflow & Framing Checks** | `4/4` `TLAST` OK · `0` row overflows · `0` col overflows (under 1-in-17 backpressure) |
| **Measured Single-Frame Latency** | `8,645` cycles (`34.58 µs`) unthrottled · `8,901` cycles (`35.60 µs`) with 1-in-17 backpressure |
| **Sustained Ping-Pong Throughput** | **`61.0 kFPS`** (`1` $64\times64$ heatmap every `4,096` cycles = `16.38 µs` @ 250 MHz) |
| **Live `win_en` Toggle (5-Drone Swarm)** | Hann cuts 95th-pct sidelobe leakage by **`12.1 dB`** (`-27.1 → -39.2 dB`); full-scale rect (`1.076×`) verifies live `col_ovflo = 1` assertion |

![Live ZUBoard 1CG 250 MHz Hardware ILA Capture](reports/zuboard_ila_capture.png)

![Live ZUBoard 1CG Silicon Rectangular vs Hann Comparison](reports/silicon_rect_vs_hann.png)

---

## Package Contents

- `README.md` — This guide
- `rtl/axis_hann_window_64x64.v` — Synthesizable 2-stage separable 2D Hann window & aperture padder (Verilog-2001)
- `rtl/axis_transpose_64x64.v` — Synthesizable ping-pong BRAM 64×64 transpose (Verilog-2001)
- `rtl/axis_mag2_power.v` — Synthesizable 2-stage pipelined $I^2 + Q^2$ power detector (Verilog-2001)
- `sim/tb_spatial_2dfft.sv` — SystemVerilog AXI4-Stream testbench with overflow & backpressure checks
- `sim/tb_spatial_2dfft.wcfg` — Pre-configured Vivado waveform view (Hann window + AXI4-Stream + transpose banks + status)
- `sim/stim_s{0,1,2,3}.hex` & `sim/golden_reference.json` — Pre-generated raw $\lambda/4$ IQ test vectors (1, 2, grazing, and 5-drone swarm) & golden reference
- `scripts/build_vivado_bd.tcl` — One-command board-agnostic Vivado builder, simulator, synthesizer, and routed `impl_1` runner
- `scripts/generate_vectors.py` — Synthetic $\lambda/4$ phased-array raw IQ generator
- `scripts/verify_and_report.py` — Bit-accurate HW-vs-golden verifier & interactive HTML report generator
- `reports/vivado_bd_screenshot.png` & `reports/spatial_2dfft_bd.pdf` — Native Vivado 2024.2 5-stage Block Design diagram
- `reports/xsim_waveform_handshake.png` — Vivado `xsim` AXI4-Stream handshake, Hann taper & backpressure waveform capture
- `reports/zuboard_ila_capture.png`, `reports/silicon_rect_vs_hann.png` & `reports/silicon_hil_summary.json` — Live ZUBoard 1CG 250 MHz hardware ILA capture, live Rectangular vs. Hann comparison & silicon parity receipt
- `reports/vivado_2dfft_verification.html` — Self-contained interactive Plotly verification report
- `reports/utilization_impl.txt`, `reports/timing_impl.txt`, `reports/utilization_synth.txt`, `reports/timing_synth.txt`, `reports/metrics.json` — Raw Vivado synthesis, routed implementation & verification logs
