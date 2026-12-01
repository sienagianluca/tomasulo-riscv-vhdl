# RTL verification

The VHDL-2008 testbenches run on Vivado XSim. The Python 3 reference model runs the same instructions in program order. With `--log`, it compares the architectural commits and the final register and memory state with the RTL run. It also checks the bus results associated with commits.

## Classic core

From the repository root, add the testbench name after `classic simulate`. The project script prints the XSim log path. The default testbench is `tb_lsu_deadlock`.

| Testbench | `--program` argument | What it checks |
| --- | --- | --- |
| `tb_lsu_deadlock` | `lsu_deadlock` | An older load supplies a waiting store. The final load sees the updated value at byte address 8. |
| `tb_dot_product` | `dot_product` | Multiply latency overlaps independent ALU work. |
| `tb_dep_test` | `dep_test` | Register dependencies, renaming, and out-of-order completion. |
| `tb_flush_store` | `flush_store` | A store on the wrong path leaves memory unchanged. |
| `tb_isa_x0` | `isa_x0` | Hardwired zero, overflow, and jump-and-link. |
| `tb_stress` | `stress` | Reuse of ROB tags and contention on the common data bus. |
| `tb_stress_ultra` | `stress_ultra` | The same stress workload with 1,000 loop iterations. |

The saved `lsu_deadlock` log comes from the original classic Vivado project. It includes the trace and register and memory dumps. The eight commits finish in 18 simulation cycles, and the final value at byte address 8 is 3.

## Extended core and arbitration experiment

```sh
vivado -mode batch -nojournal -nolog -source tcl/project.tcl -tclargs extended simulate tb_bht_demo
python3 golden_model/golden_model.py --program bht_demo \
  --log build/extended/tomasulo_extended.sim/sim_1/behav/xsim/simulate.log

vivado -mode batch -nojournal -nolog -source tcl/project.tcl -tclargs arbitration simulate tb_cdb_lsu_mul_alu
python3 golden_model/golden_model.py --program stress_ultra \
  --log build/arbitration/tomasulo_arbitration.sim/sim_1/behav/xsim/simulate.log
```

The arbitration testbenches are named `tb_cdb_<first>_<second>_<third>`. Each of the six runs executes the same stress program with the selected priority and 9,003 useful commits. In the original simulations, MUL > LSU > ALU took 12,017 cycles and LSU > MUL > ALU took 11,018 cycles. These cycle counts apply to the simulation configuration and workload.

With Vivado 2024.1 we reran the classic load/store and branch recovery tests, the extended predictor demo, and the LSU > MUL > ALU experiment. All four passed the Python comparison. The ZedBoard and OLED testbenches also passed in simulation.

## Open a project in the Vivado GUI

Use `create` in place of `simulate`, then open the generated `.xpr` under `build/<design>/`. Select a testbench in **Simulation Sources** and run **Behavioral Simulation**. XSim keeps the latest `simulate.log` for that project. Copy a log out before starting another test if you want to compare runs.

The assembly examples and [small assembler](../sim/programs/assemble_programs.py) are in `sim/programs/`. The ROMs and reference model contain their own copies of the programs. If you change a program, update both before comparing a trace.
