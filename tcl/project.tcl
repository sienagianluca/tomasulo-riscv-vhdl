# Usage: vivado -mode batch -source tcl/project.tcl -tclargs VARIANT ACTION ?TESTBENCH?
set root [file dirname [file dirname [file normalize [info script]]]]
set default_tests [dict create classic tb_lsu_deadlock extended tb_bht_demo \
    arbitration tb_cdb_alu_mul_lsu zedboard tb_zedboard]
lassign $argv variant action testbench

if {$argc < 2 || $argc > 3 || ![dict exists $default_tests $variant]
    || $action ni {create simulate bitstream}
    || ($action eq "bitstream" && $variant ne "zedboard")} {
    error "Usage: -tclargs classic|extended|arbitration|zedboard create|simulate ?TESTBENCH?, or -tclargs zedboard bitstream"
}
if {$testbench eq ""} {
    set testbench [dict get $default_tests $variant]
}

set source_dir [file join $root rtl $variant]
set sim_dir [file join $root sim $variant]
set design_top tomasulo_phase6_top
if {$variant eq "zedboard"} {
    set source_dir [file join $root board rtl]
    set sim_dir [file join $root board sim]
    set design_top zedboard_top
}

set sim_files [glob -directory $sim_dir *.vhd]
if {$variant eq "arbitration"} {
    lappend sim_files {*}[glob -directory [file join $sim_dir regression] *.vhd]
}
set testbenches {}
foreach file $sim_files {
    set entity [file rootname [file tail $file]]
    if {[string match tb_* $entity]} {
        lappend testbenches $entity
    }
}
if {$testbench ni $testbenches} {
    error "Unknown testbench '$testbench'. Available: [join [lsort $testbenches] {, }]"
}

set name "tomasulo_$variant"
set project_dir [file join $root build $variant]
file mkdir $project_dir
create_project -force $name $project_dir -part xc7z020clg484-1

set rtl_files [glob -directory $source_dir *.vhd]
add_files -norecurse -fileset sources_1 $rtl_files
add_files -norecurse -fileset sim_1 $sim_files
set_property file_type {VHDL 2008} [get_files [concat $rtl_files $sim_files]]
set_property top $design_top [get_filesets sources_1]
set_property top $testbench [get_filesets sim_1]
set_property xsim.simulate.runtime all [get_filesets sim_1]

set wave_script [file join $sim_dir waveforms.tcl]
if {[file exists $wave_script]} {
    add_files -norecurse -fileset sim_1 $wave_script
}
if {$variant eq "zedboard"} {
    add_files -norecurse -fileset constrs_1 [file join $root board zedboard.xdc]
    set ila_script [file join $root tcl add_ila.tcl]
    add_files -norecurse -fileset utils_1 $ila_script
    set_property STEPS.OPT_DESIGN.TCL.PRE $ila_script [get_runs impl_1]
}

update_compile_order -fileset sources_1
update_compile_order -fileset sim_1

switch -- $action {
    simulate {
        launch_simulation
        close_sim
        puts "Simulation log: [file join $project_dir ${name}.sim sim_1 behav xsim simulate.log]"
    }
    bitstream {
        launch_runs impl_1 -to_step write_bitstream
        wait_on_run impl_1
        set bitstream [file join $project_dir ${name}.runs impl_1 zedboard_top.bit]
        if {[get_property PROGRESS [get_runs impl_1]] ne "100%" || ![file exists $bitstream]} {
            error "ZedBoard bitstream generation failed. See the implementation run log."
        }
        puts "Bitstream: $bitstream"
    }
}
close_project
