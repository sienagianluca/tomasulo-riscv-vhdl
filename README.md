# Tomasulo out-of-order RISC-V core

We designed a 32-bit VHDL processor for eight RISC-V instructions. The core uses Tomasulo scheduling to execute instructions as operands become ready and a reorder buffer (ROB) to commit results in program order. We checked RTL traces against a sequential Python model and demonstrated six programs at 50 MHz on a Digilent ZedBoard.

## What we built

- Register renaming through a register alias table, with separate reservation stations for the ALU, multiplier, and load/store unit.
- A common data bus (CDB) that sends results to waiting instructions and the ROB. Stores update memory at commit. A branch recovery flush discards younger instructions on the wrong path.
- Support for `LW`, `SW`, `ADD`, `ADDI`, `SUB`, `BEQ`, `JAL`, and `MUL`.

```mermaid
flowchart LR
    Queue["Fetch and instruction queue"] --> Issue["Issue and register renaming"]
    Issue --> Stations["Reservation stations"]
    Stations --> Units["ALU, multiplier, and load/store unit"]
    Units --> CDB["Common data bus"]
    CDB --> Stations
    Issue --> ROB["Reorder buffer"]
    CDB --> ROB
    ROB -->|"In-order commit"| State["Registers and data memory"]
```

| Design | Source | What it shows |
| --- | --- | --- |
| Classic core | [rtl/classic](rtl/classic) | Tomasulo scheduling, in-order commit, and static branch prediction |
| Extended core | [rtl/extended](rtl/extended) | Two-bit branch prediction and store-to-load forwarding |
| Arbitration experiment | [rtl/arbitration](rtl/arbitration) | Six fixed CDB priority orders under the same test workload |
| ZedBoard demo | [board](board) | Six selectable programs with OLED, LEDs, and on-chip ILA probes |

## Verification

| Check | Result |
| --- | --- |
| RTL simulation | We compared the commit sequence, 32 registers, and 32 data-memory words with the Python reference. The load/store example passes with eight commits in 18 cycles. |
| ZedBoard hardware | We ran the demo at 50 MHz. The wrapper reports the observed and expected values. The [ILA capture](docs/ila-lsu-deadlock.png) shows part of the load/store demo on the board. |
| Post-route static timing | The isolated classic core met timing at 77.2 MHz in the original project. The board top was implemented for 50 MHz. |

## Run a check

With Python 3, run the checker from this directory on the [saved XSim log](docs/lsu-deadlock-xsim.txt). It should report `"status": "PASS"`.

```sh
python3 golden_model/golden_model.py --program lsu_deadlock --log docs/lsu-deadlock-xsim.txt
```

With Vivado and XSim on your PATH, run the same VHDL test and check the new trace. The original projects used Vivado 2024.2.2. We checked the simulation steps below with Vivado 2024.1 from a fresh copy.

```sh
vivado -mode batch -nojournal -nolog -source tcl/project.tcl -tclargs classic simulate
python3 golden_model/golden_model.py --program lsu_deadlock \
  --log build/classic/tomasulo_classic.sim/sim_1/behav/xsim/simulate.log
```

The [verification guide](docs/verification.md) covers the other testbenches and how to interpret the traces. The [ZedBoard guide](docs/zedboard.md) explains how to build and use the demo.

An academic project developed by **Gianluca Siena and Riccardo Danei** under the supervision of **Marcello Barbirotta**.
