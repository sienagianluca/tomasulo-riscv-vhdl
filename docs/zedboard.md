# ZedBoard demo

The board design targets the Zynq-7020 `xc7z020clg484-1`. The wrapper divides the 100 MHz board clock by two and runs the core and ILA at 50 MHz. The OLED displays the observed word, expected word, and test status.

## Build and program

From the repository root, with Vivado and Zynq-7000 device support installed, run:

```sh
vivado -mode batch -nojournal -nolog -source tcl/project.tcl -tclargs zedboard bitstream
```

The build uses [zedboard.xdc](../board/zedboard.xdc) and inserts the ILA with [add_ila.tcl](../tcl/add_ila.tcl). It generates `zedboard_top.bit` and `zedboard_top.ltx` in `build/zedboard/tomasulo_zedboard.runs/impl_1/`. A rebuild in Vivado 2024.1 completed and met the timing constraints. With the board powered off, check that the J18 VADJ jumper is set to **1.8 V** for the three pushbuttons. Connect the J17 PROG USB port, then use Vivado Hardware Manager to program the bitstream over JTAG and load its probes file.

## Run a program

- **BTNR** and **BTNL** select the next and previous program. **BTNC** restarts the current program.
- **LD1** lights on pass. **LD0** lights on failure or timeout.
- The default dot-product program should show `GOT 0000001C` and `EXP 0000001C`. The other programs exercise dependencies, load/store ordering, branch recovery, register x0, and stress cases.

## Hardware evidence

![ZedBoard ILA capture during the load/store progress test](ila-lsu-deadlock.png)

The capture is from the original 50 MHz hardware demo. It shows a selected interval of the load/store progress test with the expected result word of 3. It predates the final LED mapping included in this repository. The original post-route report for the full board top recorded +3.210 ns worst setup slack and +0.024 ns worst hold slack.

To exercise the wrapper without a board, run `zedboard simulate` with [the project script](../tcl/project.tcl). The default testbench checks the six program selections, buttons, reset, and timeout behavior. Pass `tb_oled_result` as the third argument to check the OLED controller.
