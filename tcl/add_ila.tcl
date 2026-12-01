# Inserimento ILA e associazione delle 27 sonde del processore Tomasulo
# Eseguito prima di opt_design sul netlist sintetizzato

if {![info exists out]} {
    set out "."
}
set map_file ""
catch {
    set map_file [open [file join $out probe_map.txt] w]
}

# Creazione del core ILA nel dominio clock_core a 50 MHz
create_debug_core ila_tomasulo ila
set_property C_DATA_DEPTH 1024 [get_debug_cores ila_tomasulo]
set_property C_INPUT_PIPE_STAGES 1 [get_debug_cores ila_tomasulo]
set_property ALL_PROBE_SAME_MU true [get_debug_cores ila_tomasulo]
set_property ALL_PROBE_SAME_MU_CNT 1 [get_debug_cores ila_tomasulo]
connect_debug_port ila_tomasulo/clk [get_nets clock_core]

# probe0: reset_core (1 bit)
set_property port_width 1 [get_debug_ports ila_tomasulo/probe0]
connect_debug_port ila_tomasulo/probe0 [get_nets {reset_core}]
if {$map_file ne ""} { puts $map_file "probe0: reset_core, 1 bit" }

# probe1: dbg_pc (32 bit)
create_debug_port ila_tomasulo probe
set_property port_width 32 [get_debug_ports ila_tomasulo/probe1]
connect_debug_port ila_tomasulo/probe1 [get_nets [list {dbg_pc[0]} {dbg_pc[1]} {dbg_pc[2]} {dbg_pc[3]} {dbg_pc[4]} {dbg_pc[5]} {dbg_pc[6]} {dbg_pc[7]} {dbg_pc[8]} {dbg_pc[9]} {dbg_pc[10]} {dbg_pc[11]} {dbg_pc[12]} {dbg_pc[13]} {dbg_pc[14]} {dbg_pc[15]} {dbg_pc[16]} {dbg_pc[17]} {dbg_pc[18]} {dbg_pc[19]} {dbg_pc[20]} {dbg_pc[21]} {dbg_pc[22]} {dbg_pc[23]} {dbg_pc[24]} {dbg_pc[25]} {dbg_pc[26]} {dbg_pc[27]} {dbg_pc[28]} {dbg_pc[29]} {dbg_pc[30]} {dbg_pc[31]}]]
if {$map_file ne ""} { puts $map_file "probe1: dbg_pc, 32 bit" }

# probe2: dbg_cdb_valid (1 bit)
create_debug_port ila_tomasulo probe
set_property port_width 1 [get_debug_ports ila_tomasulo/probe2]
connect_debug_port ila_tomasulo/probe2 [get_nets {dbg_cdb_valid}]
if {$map_file ne ""} { puts $map_file "probe2: dbg_cdb_valid, 1 bit" }

# probe3: dbg_cdb_tag (3 bit)
create_debug_port ila_tomasulo probe
set_property port_width 3 [get_debug_ports ila_tomasulo/probe3]
connect_debug_port ila_tomasulo/probe3 [get_nets [list {dbg_cdb_tag[0]} {dbg_cdb_tag[1]} {dbg_cdb_tag[2]}]]
if {$map_file ne ""} { puts $map_file "probe3: dbg_cdb_tag, 3 bit" }

# probe4: dbg_cdb_value (32 bit)
create_debug_port ila_tomasulo probe
set_property port_width 32 [get_debug_ports ila_tomasulo/probe4]
connect_debug_port ila_tomasulo/probe4 [get_nets [list {dbg_cdb_value[0]} {dbg_cdb_value[1]} {dbg_cdb_value[2]} {dbg_cdb_value[3]} {dbg_cdb_value[4]} {dbg_cdb_value[5]} {dbg_cdb_value[6]} {dbg_cdb_value[7]} {dbg_cdb_value[8]} {dbg_cdb_value[9]} {dbg_cdb_value[10]} {dbg_cdb_value[11]} {dbg_cdb_value[12]} {dbg_cdb_value[13]} {dbg_cdb_value[14]} {dbg_cdb_value[15]} {dbg_cdb_value[16]} {dbg_cdb_value[17]} {dbg_cdb_value[18]} {dbg_cdb_value[19]} {dbg_cdb_value[20]} {dbg_cdb_value[21]} {dbg_cdb_value[22]} {dbg_cdb_value[23]} {dbg_cdb_value[24]} {dbg_cdb_value[25]} {dbg_cdb_value[26]} {dbg_cdb_value[27]} {dbg_cdb_value[28]} {dbg_cdb_value[29]} {dbg_cdb_value[30]} {dbg_cdb_value[31]}]]
if {$map_file ne ""} { puts $map_file "probe4: dbg_cdb_value, 32 bit" }

# probe5: dbg_cdb_dest (5 bit)
create_debug_port ila_tomasulo probe
set_property port_width 5 [get_debug_ports ila_tomasulo/probe5]
connect_debug_port ila_tomasulo/probe5 [get_nets [list {dbg_cdb_dest[0]} {dbg_cdb_dest[1]} {dbg_cdb_dest[2]} {dbg_cdb_dest[3]} {dbg_cdb_dest[4]}]]
if {$map_file ne ""} { puts $map_file "probe5: dbg_cdb_dest, 5 bit" }

# probe6: dbg_alu_cdb_stall (1 bit)
create_debug_port ila_tomasulo probe
set_property port_width 1 [get_debug_ports ila_tomasulo/probe6]
connect_debug_port ila_tomasulo/probe6 [get_nets {dbg_alu_cdb_stall}]
if {$map_file ne ""} { puts $map_file "probe6: dbg_alu_cdb_stall, 1 bit" }

# probe7: dbg_lsu_cdb_stall (1 bit)
create_debug_port ila_tomasulo probe
set_property port_width 1 [get_debug_ports ila_tomasulo/probe7]
connect_debug_port ila_tomasulo/probe7 [get_nets {dbg_lsu_cdb_stall}]
if {$map_file ne ""} { puts $map_file "probe7: dbg_lsu_cdb_stall, 1 bit" }

# probe8: dbg_commit_ack (1 bit)
create_debug_port ila_tomasulo probe
set_property port_width 1 [get_debug_ports ila_tomasulo/probe8]
connect_debug_port ila_tomasulo/probe8 [get_nets {dbg_commit_ack}]
if {$map_file ne ""} { puts $map_file "probe8: dbg_commit_ack, 1 bit" }

# probe9: dbg_commit_pc (32 bit)
create_debug_port ila_tomasulo probe
set_property port_width 32 [get_debug_ports ila_tomasulo/probe9]
connect_debug_port ila_tomasulo/probe9 [get_nets [list {dbg_commit_pc[0]} {dbg_commit_pc[1]} {dbg_commit_pc[2]} {dbg_commit_pc[3]} {dbg_commit_pc[4]} {dbg_commit_pc[5]} {dbg_commit_pc[6]} {dbg_commit_pc[7]} {dbg_commit_pc[8]} {dbg_commit_pc[9]} {dbg_commit_pc[10]} {dbg_commit_pc[11]} {dbg_commit_pc[12]} {dbg_commit_pc[13]} {dbg_commit_pc[14]} {dbg_commit_pc[15]} {dbg_commit_pc[16]} {dbg_commit_pc[17]} {dbg_commit_pc[18]} {dbg_commit_pc[19]} {dbg_commit_pc[20]} {dbg_commit_pc[21]} {dbg_commit_pc[22]} {dbg_commit_pc[23]} {dbg_commit_pc[24]} {dbg_commit_pc[25]} {dbg_commit_pc[26]} {dbg_commit_pc[27]} {dbg_commit_pc[28]} {dbg_commit_pc[29]} {dbg_commit_pc[30]} {dbg_commit_pc[31]}]]
if {$map_file ne ""} { puts $map_file "probe9: dbg_commit_pc, 32 bit" }

# probe10: dbg_commit_we (1 bit)
create_debug_port ila_tomasulo probe
set_property port_width 1 [get_debug_ports ila_tomasulo/probe10]
connect_debug_port ila_tomasulo/probe10 [get_nets {dbg_commit_we}]
if {$map_file ne ""} { puts $map_file "probe10: dbg_commit_we, 1 bit" }

# probe11: dbg_commit_tag (3 bit)
create_debug_port ila_tomasulo probe
set_property port_width 3 [get_debug_ports ila_tomasulo/probe11]
connect_debug_port ila_tomasulo/probe11 [get_nets [list {dbg_commit_tag[0]} {dbg_commit_tag[1]} {dbg_commit_tag[2]}]]
if {$map_file ne ""} { puts $map_file "probe11: dbg_commit_tag, 3 bit" }

# probe12: dbg_commit_rd (5 bit)
create_debug_port ila_tomasulo probe
set_property port_width 5 [get_debug_ports ila_tomasulo/probe12]
connect_debug_port ila_tomasulo/probe12 [get_nets [list {dbg_commit_rd[0]} {dbg_commit_rd[1]} {dbg_commit_rd[2]} {dbg_commit_rd[3]} {dbg_commit_rd[4]}]]
if {$map_file ne ""} { puts $map_file "probe12: dbg_commit_rd, 5 bit" }

# probe13: dbg_commit_value (32 bit)
create_debug_port ila_tomasulo probe
set_property port_width 32 [get_debug_ports ila_tomasulo/probe13]
connect_debug_port ila_tomasulo/probe13 [get_nets [list {dbg_commit_value[0]} {dbg_commit_value[1]} {dbg_commit_value[2]} {dbg_commit_value[3]} {dbg_commit_value[4]} {dbg_commit_value[5]} {dbg_commit_value[6]} {dbg_commit_value[7]} {dbg_commit_value[8]} {dbg_commit_value[9]} {dbg_commit_value[10]} {dbg_commit_value[11]} {dbg_commit_value[12]} {dbg_commit_value[13]} {dbg_commit_value[14]} {dbg_commit_value[15]} {dbg_commit_value[16]} {dbg_commit_value[17]} {dbg_commit_value[18]} {dbg_commit_value[19]} {dbg_commit_value[20]} {dbg_commit_value[21]} {dbg_commit_value[22]} {dbg_commit_value[23]} {dbg_commit_value[24]} {dbg_commit_value[25]} {dbg_commit_value[26]} {dbg_commit_value[27]} {dbg_commit_value[28]} {dbg_commit_value[29]} {dbg_commit_value[30]} {dbg_commit_value[31]}]]
if {$map_file ne ""} { puts $map_file "probe13: dbg_commit_value, 32 bit" }

# probe14: dbg_commit_is_branch (1 bit)
create_debug_port ila_tomasulo probe
set_property port_width 1 [get_debug_ports ila_tomasulo/probe14]
connect_debug_port ila_tomasulo/probe14 [get_nets {dbg_commit_is_branch}]
if {$map_file ne ""} { puts $map_file "probe14: dbg_commit_is_branch, 1 bit" }

# probe15: dbg_mem_addr (32 bit)
create_debug_port ila_tomasulo probe
set_property port_width 32 [get_debug_ports ila_tomasulo/probe15]
connect_debug_port ila_tomasulo/probe15 [get_nets [list {dbg_mem_addr[0]} {dbg_mem_addr[1]} {dbg_mem_addr[2]} {dbg_mem_addr[3]} {dbg_mem_addr[4]} {dbg_mem_addr[5]} {dbg_mem_addr[6]} {dbg_mem_addr[7]} {dbg_mem_addr[8]} {dbg_mem_addr[9]} {dbg_mem_addr[10]} {dbg_mem_addr[11]} {dbg_mem_addr[12]} {dbg_mem_addr[13]} {dbg_mem_addr[14]} {dbg_mem_addr[15]} {dbg_mem_addr[16]} {dbg_mem_addr[17]} {dbg_mem_addr[18]} {dbg_mem_addr[19]} {dbg_mem_addr[20]} {dbg_mem_addr[21]} {dbg_mem_addr[22]} {dbg_mem_addr[23]} {dbg_mem_addr[24]} {dbg_mem_addr[25]} {dbg_mem_addr[26]} {dbg_mem_addr[27]} {dbg_mem_addr[28]} {dbg_mem_addr[29]} {dbg_mem_addr[30]} {dbg_mem_addr[31]}]]
if {$map_file ne ""} { puts $map_file "probe15: dbg_mem_addr, 32 bit" }

# probe16: dbg_flush (1 bit)
create_debug_port ila_tomasulo probe
set_property port_width 1 [get_debug_ports ila_tomasulo/probe16]
connect_debug_port ila_tomasulo/probe16 [get_nets {dbg_flush}]
if {$map_file ne ""} { puts $map_file "probe16: dbg_flush, 1 bit" }

# probe17: dbg_flush_pc (32 bit)
create_debug_port ila_tomasulo probe
set_property port_width 32 [get_debug_ports ila_tomasulo/probe17]
connect_debug_port ila_tomasulo/probe17 [get_nets [list {dbg_flush_pc[0]} {dbg_flush_pc[1]} {dbg_flush_pc[2]} {dbg_flush_pc[3]} {dbg_flush_pc[4]} {dbg_flush_pc[5]} {dbg_flush_pc[6]} {dbg_flush_pc[7]} {dbg_flush_pc[8]} {dbg_flush_pc[9]} {dbg_flush_pc[10]} {dbg_flush_pc[11]} {dbg_flush_pc[12]} {dbg_flush_pc[13]} {dbg_flush_pc[14]} {dbg_flush_pc[15]} {dbg_flush_pc[16]} {dbg_flush_pc[17]} {dbg_flush_pc[18]} {dbg_flush_pc[19]} {dbg_flush_pc[20]} {dbg_flush_pc[21]} {dbg_flush_pc[22]} {dbg_flush_pc[23]} {dbg_flush_pc[24]} {dbg_flush_pc[25]} {dbg_flush_pc[26]} {dbg_flush_pc[27]} {dbg_flush_pc[28]} {dbg_flush_pc[29]} {dbg_flush_pc[30]} {dbg_flush_pc[31]}]]
if {$map_file ne ""} { puts $map_file "probe17: dbg_flush_pc, 32 bit" }

# probe18: dbg_issue_we (1 bit)
create_debug_port ila_tomasulo probe
set_property port_width 1 [get_debug_ports ila_tomasulo/probe18]
connect_debug_port ila_tomasulo/probe18 [get_nets {dbg_issue_we}]
if {$map_file ne ""} { puts $map_file "probe18: dbg_issue_we, 1 bit" }

# probe19: dbg_issue_pc (32 bit)
create_debug_port ila_tomasulo probe
set_property port_width 32 [get_debug_ports ila_tomasulo/probe19]
connect_debug_port ila_tomasulo/probe19 [get_nets [list {dbg_issue_pc[0]} {dbg_issue_pc[1]} {dbg_issue_pc[2]} {dbg_issue_pc[3]} {dbg_issue_pc[4]} {dbg_issue_pc[5]} {dbg_issue_pc[6]} {dbg_issue_pc[7]} {dbg_issue_pc[8]} {dbg_issue_pc[9]} {dbg_issue_pc[10]} {dbg_issue_pc[11]} {dbg_issue_pc[12]} {dbg_issue_pc[13]} {dbg_issue_pc[14]} {dbg_issue_pc[15]} {dbg_issue_pc[16]} {dbg_issue_pc[17]} {dbg_issue_pc[18]} {dbg_issue_pc[19]} {dbg_issue_pc[20]} {dbg_issue_pc[21]} {dbg_issue_pc[22]} {dbg_issue_pc[23]} {dbg_issue_pc[24]} {dbg_issue_pc[25]} {dbg_issue_pc[26]} {dbg_issue_pc[27]} {dbg_issue_pc[28]} {dbg_issue_pc[29]} {dbg_issue_pc[30]} {dbg_issue_pc[31]}]]
if {$map_file ne ""} { puts $map_file "probe19: dbg_issue_pc, 32 bit" }

# probe20: dbg_issue_tag (3 bit)
create_debug_port ila_tomasulo probe
set_property port_width 3 [get_debug_ports ila_tomasulo/probe20]
connect_debug_port ila_tomasulo/probe20 [get_nets [list {dbg_issue_tag[0]} {dbg_issue_tag[1]} {dbg_issue_tag[2]}]]
if {$map_file ne ""} { puts $map_file "probe20: dbg_issue_tag, 3 bit" }

# probe21: mem_we (1 bit)
create_debug_port ila_tomasulo probe
set_property port_width 1 [get_debug_ports ila_tomasulo/probe21]
connect_debug_port ila_tomasulo/probe21 [get_nets {mem_we}]
if {$map_file ne ""} { puts $map_file "probe21: mem_we, 1 bit" }

# probe22: mem_data (32 bit)
create_debug_port ila_tomasulo probe
set_property port_width 32 [get_debug_ports ila_tomasulo/probe22]
connect_debug_port ila_tomasulo/probe22 [get_nets [list {mem_data[0]} {mem_data[1]} {mem_data[2]} {mem_data[3]} {mem_data[4]} {mem_data[5]} {mem_data[6]} {mem_data[7]} {mem_data[8]} {mem_data[9]} {mem_data[10]} {mem_data[11]} {mem_data[12]} {mem_data[13]} {mem_data[14]} {mem_data[15]} {mem_data[16]} {mem_data[17]} {mem_data[18]} {mem_data[19]} {mem_data[20]} {mem_data[21]} {mem_data[22]} {mem_data[23]} {mem_data[24]} {mem_data[25]} {mem_data[26]} {mem_data[27]} {mem_data[28]} {mem_data[29]} {mem_data[30]} {mem_data[31]}]]
if {$map_file ne ""} { puts $map_file "probe22: mem_data, 32 bit" }

# probe23: result_word (32 bit)
create_debug_port ila_tomasulo probe
set_property port_width 32 [get_debug_ports ila_tomasulo/probe23]
connect_debug_port ila_tomasulo/probe23 [get_nets [list {result_word[0]} {result_word[1]} {result_word[2]} {result_word[3]} {result_word[4]} {result_word[5]} {result_word[6]} {result_word[7]} {result_word[8]} {result_word[9]} {result_word[10]} {result_word[11]} {result_word[12]} {result_word[13]} {result_word[14]} {result_word[15]} {result_word[16]} {result_word[17]} {result_word[18]} {result_word[19]} {result_word[20]} {result_word[21]} {result_word[22]} {result_word[23]} {result_word[24]} {result_word[25]} {result_word[26]} {result_word[27]} {result_word[28]} {result_word[29]} {result_word[30]} {result_word[31]}]]
if {$map_file ne ""} { puts $map_file "probe23: result_word, 32 bit" }

# probe24: result_valid (1 bit)
create_debug_port ila_tomasulo probe
set_property port_width 1 [get_debug_ports ila_tomasulo/probe24]
connect_debug_port ila_tomasulo/probe24 [get_nets {result_valid}]
if {$map_file ne ""} { puts $map_file "probe24: result_valid, 1 bit" }

# probe25: selected_test (3 bit)
create_debug_port ila_tomasulo probe
set_property port_width 3 [get_debug_ports ila_tomasulo/probe25]
connect_debug_port ila_tomasulo/probe25 [get_nets [list {selected_test[0]} {selected_test[1]} {selected_test[2]}]]
if {$map_file ne ""} { puts $map_file "probe25: selected_test, 3 bit (0..5)" }

# probe26: test_pass (1 bit)
create_debug_port ila_tomasulo probe
set_property port_width 1 [get_debug_ports ila_tomasulo/probe26]
connect_debug_port ila_tomasulo/probe26 [get_nets test_pass]
if {$map_file ne ""} { puts $map_file "probe26: test_pass, 1 bit" }

if {$map_file ne ""} {
    catch { close $map_file }
}

# Configurazione del clock per il debug hub
set_property C_CLK_INPUT_FREQ_HZ 50000000 [get_debug_cores dbg_hub]
connect_debug_port dbg_hub/clk [get_nets clock_core]
