# FPGA-Based INT8 CNN Accelerator with Shared 48-Lane MAC Array

A fixed-shape Verilog INT8 CNN accelerator for the Digilent Zybo Z7-10 (Zynq-7000 XC7Z010). The design uses a shared pipelined MAC array, BRAM-based feature buffering and AXI-connected parameter storage. It implements a ten-output forecasting network suitable for CPU temperature prediction when trained parameters are supplied.

## Project Overview

The Zynq processing system accesses two feature buffers and a parameter BRAM through AXI SmartConnect. An AXI GPIO provides a start signal and returns completion and controller debug state. The accelerator performs fixed-shape convolution, pooling, feature aggregation, and fully connected computation. The source archive includes RTL, Vivado block-design scripts and historical implementation/simulation logs; it does not include the training pipeline, trained parameters, ARM application or original self-checking testbench.

## Model Architecture

```text
Input (100 x 12)
  -> Conv1D (kernel 3, 16 filters) + ReLU: 98 x 16
  -> MaxPool1D (size 2): 49 x 16
  -> Conv1D (kernel 3, 32 filters) + ReLU: 47 x 32
       |-> Global Average Pooling: 32
       |-> Last temporal feature: 32
  -> Concatenate: 64
  -> FC1 (64 -> 32) + ReLU
  -> FC2 (32 -> 10), signed linear output
```

## Hardware Architecture

- Shared 48-lane signed INT8 multiplier array with INT32 accumulation and an eight-cycle MAC pipeline.
- Conv1 uses 36 active lanes per filter; two filters share each parameter record and execute separately. Conv2 uses all 48 lanes per filter.
- FC1 evaluates 64 inputs in two passes (48 + 16); FC2 uses 32 input lanes. The same physical array is reused.
- Pipelined requantization uses a signed multiplier, configurable shift, round-to-nearest (ties away from zero), and saturation. ReLU outputs are clamped to 0..127; signed linear outputs to -127..127.
- FSM-based sequencing, sliding-window input, shared output packing, streaming GAP and LAST extraction.
- Two 8 KiB feature BRAMs and a 16 KiB parameter BRAM; 32-bit ARM-facing and 128-bit accelerator-facing ports.
- The controller waits for results between MAC requests; the eight-cycle datapath latency is not the complete network latency
![Accelerator Architecture](architecture.png)
## ARM Memory Map

| Region | Base address | Size |
|---|---|---:|
| Feature A | `0x40000000` | 8 KiB |
| AXI GPIO | `0x41200000` | 64 KiB aperture |
| Feature B | `0x42000000` | 8 KiB |
| Parameters | `0x44000000` | 16 KiB |

The adapters use 32-bit byte addresses. Each parameter record is 128 bytes, assembled from eight 128-bit beats. Parameter offsets relative to the PARAM base: Conv1 `0x0000`, Conv2 `0x0400`, FC1 `0x1400`, FC2 `0x2400`.

## Verification Results

The archived Vivado XSim log reports three full-random cases (seed `0x48a12026`), with randomized inputs, weights and biases. Each case passes eight reported stage checks: Conv2 stream, GAP, LAST, Feature64, FC1 accumulator/output and FC2 accumulator/output. The parameter adapter ordering test also passes. All ten FC2 outputs match the reference in each case.

| Metric | Historical reported result |
|---|---:|
| Full-random cases | 3/3 PASS |
| Reported stage comparisons | 24/24 PASS (8 per case) |
| Cycles per case | 93,164 |
| Calculated compute latency at 100 MHz | 0.93164 ms |

The latency is calculated from the simulation cycle count at the implemented clock, not measured ARM-to-accelerator or board-level latency. No ARM speedup or temperature prediction accuracy is claimed for this version.

## FPGA Implementation Results

Vivado 2025.1, device `xc7z010clg400-1`. The historical reports are dated July 26, 2026.

| Metric | Full design |
|---|---:|
| Clock | 100 MHz |
| Slice LUTs | 10,939 / 17,600 (62.15%) |
| Slice registers | 12,107 / 35,200 (34.39%) |
| BRAM tiles | 12 / 60 (20%) |
| DSP slices | 75 / 80 (93.75%) |
| WNS | +0.453 ns |
| TNS | 0.000 ns |
| WHS | +0.014 ns |
| Failed routing nets | 0 |
| Estimated on-chip power | 1.880 W |

The separately synthesized accelerator IP reports 4,376 LUTs, 4,446 registers, 0 internal BRAM tiles and 75 DSPs. External feature/parameter BRAMs are part of the full design. Power is a Vivado estimate (medium confidence), not a physical measurement. Timing is closed at 100 MHz, not a measured maximum frequency. The archived reports establish historical results; the reorganized repository has not been rebuilt.

## Repository Structure

```text
.
├── rtl/                     # 15 original Verilog modules
│   ├── top/                 # Accelerator integration
│   ├── controller/          # CNN sequencing FSM
│   ├── datapath/            # Shared MAC, requantization, CNN layers, packing
│   └── memory/              # BRAM adapters and feature I/O
├── tcl/                     # Block-design creation and repair scripts
│   └── archive/             # Earlier creation script (reference only)
├── wrapper/                 # Original generated Zynq wrapper (reference)
├── reports/
│   ├── implementation/      # Timing, utilization, routing, power, DRC
│   ├── synthesis/           # Accelerator-only utilization
│   ├── simulation/          # Original XSim logs
│   └── original_package_notes.txt
├── Report.pdf               # Technical report
├── .gitignore
└── README.md
```

## Recreate the Vivado Design

Use Vivado 2025.1 and install the applicable Digilent board files if available. From the Vivado Tcl console, with the repository root as working directory:

```tcl
source tcl/create_zybo_acc_bd.tcl
```

This entry point is based on the supplied V4 clean script, relocated to `tcl/` with its explicit RTL source list updated for the grouped folders. All 15 Verilog modules are byte-for-byte unchanged. It creates the project under `zybo_acc_project/`. Use the generated wrapper rather than adding the reference wrapper twice. Run synthesis and implementation in Vivado to obtain fresh reports. The repair script is intended only for an existing open project. The older script in `tcl/archive/` is retained unchanged for reference, not as a build entry point. Some older comments describe word addressing, but the active V4 configuration enables 32-bit byte addressing.

The original testbench `tb_accelerator_mac48_python_match_selfcheck.v` is referenced by the logs but missing from the archive. The reported simulation cannot be independently repeated from this repository alone. Training and ARM-side deployment files are also missing; add the matching versions rather than mixing them with a previous 24- or 72-lane design.

## Tools and Hardware

Verilog HDL, AMD Vivado 2025.1, XSim, Zynq-7000, Digilent Zybo Z7-10.

## Author

Nguyen Trinh Khanh Linh

