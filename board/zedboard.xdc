# ZedBoard XC7Z020-CLG484-1. Mappatura verificata sul Master XDC Digilent:
# https://github.com/Digilent/digilent-xdc/blob/master/Zedboard-Master.xdc
# I bank 13 e 33 sono a 3,3 V; bank 34 (pulsanti) usa VADJ = 1,8 V.
# Prima dell'uso verificare che J18 sulla scheda sia impostato a 1,8 V.

set_property PACKAGE_PIN Y9 [get_ports clk_100]
set_property IOSTANDARD LVCMOS33 [get_ports clk_100]
create_clock -name clk_100 -period 10.000 [get_ports clk_100]
set_clock_uncertainty 0.100 [get_clocks clk_100]
# Il clock fisico di ingresso non cambia: il wrapper divide realmente per due.
create_generated_clock -name clk_core -source [get_ports clk_100] -divide_by 2 [get_pins clock_divider_reg/Q]
set_clock_uncertainty 0.100 [get_clocks clk_core]

set_property PACKAGE_PIN P16 [get_ports btn_c]
set_property IOSTANDARD LVCMOS18 [get_ports btn_c]
# Il pulsante e asincrono: si esclude solo il percorso verso il primo FF.
# Il percorso fra i due FF sincronizzatori resta temporizzato.
set_property PACKAGE_PIN N15 [get_ports btn_l]
set_property PACKAGE_PIN R18 [get_ports btn_r]
set_property IOSTANDARD LVCMOS18 [get_ports {btn_l btn_r}]
# Pulsanti asincroni: si esclude soltanto il primo FF, non il resto del debounce.
set_false_path -from [get_ports {btn_c btn_l btn_r}] -to [get_pins -hier -regexp {.*keys/sync_a_reg\[[0-2]\]/D}]

# Assegnazioni esplicite: il lettore XDC non applica il ciclo Tcl precedente.
set_property PACKAGE_PIN T22 [get_ports {led[0]}]
set_property PACKAGE_PIN T21 [get_ports {led[1]}]
set_property PACKAGE_PIN U22 [get_ports {led[2]}]
set_property PACKAGE_PIN U21 [get_ports {led[3]}]
set_property PACKAGE_PIN V22 [get_ports {led[4]}]
set_property PACKAGE_PIN W22 [get_ports {led[5]}]
set_property PACKAGE_PIN U19 [get_ports {led[6]}]
set_property PACKAGE_PIN U14 [get_ports {led[7]}]
set_property IOSTANDARD LVCMOS33 [get_ports {led[*]}]
set_property DRIVE 8 [get_ports {led[*]}]
set_property SLEW SLOW [get_ports {led[*]}]
# OLED integrato, bank 13 a 3,3 V (Master XDC Digilent).
set_property PACKAGE_PIN U10 [get_ports oled_dc]
set_property PACKAGE_PIN U9 [get_ports oled_res]
set_property PACKAGE_PIN AB12 [get_ports oled_sclk]
set_property PACKAGE_PIN AA12 [get_ports oled_sdin]
set_property PACKAGE_PIN U11 [get_ports oled_vbat]
set_property PACKAGE_PIN U12 [get_ports oled_vdd]
set_property IOSTANDARD LVCMOS33 [get_ports {oled_*}]
set_property SLEW SLOW [get_ports {oled_*}]
set_property DRIVE 8 [get_ports {oled_*}]
# SPI a 500 kHz, generato tramite enable nel dominio a 50 MHz.
# Uscite registrate: il budget di 20 ns e molto piu stretto del bit SPI.
set_output_delay 0.000 -clock clk_core [get_ports {oled_*}]
# I LED non sono una interfaccia sincrona esterna. Il vincolo a zero
# permette comunque di controllare i cammini di uscita rispetto al clock PL.
set_output_delay 0.000 -clock clk_core [get_ports {led[*]}]
set_property CFGBVS VCCO [current_design]
set_property CONFIG_VOLTAGE 3.3 [current_design]
