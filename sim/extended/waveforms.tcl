# Vista essenziale caricata automaticamente da Vivado/XSim 2024.2.
# Gli eventi principali restano visibili; i dettagli si aprono dai gruppi richiusi.
# Nessuna modifica a stimoli, durata del run o contenuto del simulate.log.

namespace eval ::tomasulo_waveforms {
    variable config
    variable groups

    proc signals {base definitions {parent ""}} {
        variable config
        if {$parent eq ""} {set parent $config}
        foreach {name radix} $definitions {
            set objects [get_objects -quiet "${base}/${name}"]
            if {[llength $objects] != 1} {
                error "Waveform Tomasulo: segnale non trovato: ${base}/${name}"
            }
            set waves [add_wave -into $parent -radix $radix $objects]
            set_wave_prop isExpanded false $waves
        }
    }

    proc group {name {expanded false}} {
        variable config
        variable groups
        set item [add_wave_group -into $config $name]
        lappend groups [list $item $expanded]
        return $item
    }

    proc divider {name} {
        variable config
        add_wave_divider -into $config $name
    }

    proc build {} {
        variable config
        variable groups
        set groups {}
        set bench ""
        foreach name {tb_dep_test tb_dot_product tb_lsu_deadlock tb_flush_store tb_isa_x0 tb_stress tb_stress_ultra tb_bht_demo} {
            if {[llength [get_objects -quiet "/${name}/clk"]] == 1} {
                set bench /$name
                break
            }
        }
        if {$bench eq ""} {error "Waveform Tomasulo: nessuno dei testbench dell'esteso e attivo"}
        set view_name [file tail $bench]
        set is_ultra [expr {$view_name eq "tb_stress_ultra"}]
        set is_bht [expr {$view_name eq "tb_bht_demo"}]
        set core $bench/uut
        set previous [current_wave_config]
        set config [create_wave_config "Tomasulo_esteso_${view_name}"]
        if {$previous ne "" && ![get_property needs_save $previous]} {
            close_wave_config $previous
            current_wave_config $config
        }

        divider {01 - CLK, RESET E CONTATORI}
        signals $bench {clk bin rst bin cycles unsigned commits unsigned}
        set item [group {Monitor - ultimo commit e dump}]
        signals $bench {last_commit unsigned dump bin} $item

        if {$is_ultra} {
            set item [group {ULTRA - avanzamento e contatori degli stalli} true]
            signals $bench {
                iterations_done unsigned
                alu_stall_cycles unsigned lsu_stall_cycles unsigned 
                issue_idle_cycles unsigned max_commit_gap unsigned flush_count unsigned
            } $item
        }

        if {$is_bht} {
            set item [group {BHT - apprendimento e recovery} true]
            signals $bench {
                branch_count unsigned taken_count unsigned predicted_taken_branches unsigned
                flush_count unsigned nt_to_t_misses unsigned t_to_nt_misses unsigned finished bin
            } $item
            signals $core {issue_prediction bin} $item
            signals $core/u_dispatcher {fetch_branch bin prediction bin prediction_target hex queue_push bin} $item
        }

        divider {02 - ISSUE}
        signals $bench {issue_we bin issue_pc hex issue_tag unsigned}
        set item [group {Operandi issue e disponibilita risorse}]
        signals $core {
            issue_op unsigned issue_rd unsigned issue_vj dec issue_vk dec
            issue_qj_busy bin issue_qj_tag unsigned issue_qk_busy bin issue_qk_tag unsigned
            rob_full bin alu_rs_full bin mul_rs_full bin lsu_rs_full bin
        } $item
        if {$is_ultra} {
            signals $core/u_dispatcher {queue_empty bin valid_instr bin can_issue bin} $item
        }

        divider {03 - CDB E ARBITRAGGIO}
        signals $bench {cdb_valid bin cdb_tag unsigned cdb_rd unsigned cdb_value dec}
        signals $core {alu_cdb_stall bin  lsu_cdb_stall bin}
        set item [group {Arbitraggio e indirizzo LSU}]
        signals $core {mul_done bin lsu_done bin alu_done bin cdb_addr hex} $item

        divider {04 - COMMIT ORDINATO}
        signals $bench {ack bin commit_pc hex commit_tag unsigned reg_we bin commit_rd unsigned commit_value dec}

        divider {05 - MEMORIA}
        signals $bench {mem_we bin mem_addr hex mem_data dec}
        set item [group {Load candidata e lettura RAM}]
        signals $core {lsu_check_tag unsigned lsu_check_addr hex lsu_load_safe bin mem_rdata dec} $item
        set item [group {LSU - stazioni e operazione selezionata}]
        signals $core/u_lsu_rs {stations hex sel_exec_valid bin sel_exec_tag unsigned} $item
        set item [group {RAM dati - espandere le 32 parole}]
        signals $core/u_data_mem {ram dec} $item

        divider {06 - BRANCH E FLUSH}
        signals $bench {branch bin flush bin target hex}

        set item [group {ESTESO - predizione e forwarding}]
        signals $core {issue_prediction bin lsu_forward_hit bin lsu_forward_data dec} $item
        signals $core/u_dispatcher {fetch_branch bin prediction bin prediction_target hex} $item
        # Nel confronto BHT_ENABLED=false il generate dinamico non esiste.
        if {[llength [get_objects -quiet "$core/u_dispatcher/dynamic_prediction/u_predictor/bht"]] == 1} {
            signals $core/u_dispatcher/dynamic_prediction/u_predictor {bht bin} $item
        }

        divider {07 - ROB, RAT E REGISTER FILE}
        set item [group {ROB - testa, coda e risultati speculativi}]
        signals $core/u_rob {head_ptr unsigned tail_ptr unsigned count unsigned rob_table hex} $item
        set item [group {RAT - produttore pendente di ogni registro}]
        signals $core/u_rat {rat_table hex} $item
        set item [group {RF - espandere i 32 registri architetturali}]
        signals $core/u_rf {regs dec} $item

        divider {08 - RS E UNITA ALU/MUL}
        set item [group {ALU - stazioni e avvio esecuzione}]
        signals $core/u_alu_rs {stations hex} $item
        signals $core {alu_exec_valid bin alu_exec_op unsigned alu_exec_tag unsigned} $item
        set item [group {MUL - stazioni e pipeline dei risultati}]
        signals $core/u_mul_rs {stations hex} $item
        signals $core/u_mul_unit {pipe hex} $item
        signals $core {mul_exec_valid bin mul_exec_tag unsigned} $item

        divider {09 - FETCH E INSTRUCTION QUEUE}
        set item [group {Fetch - PC, ROM e passaggio alla coda}]
        signals $core/u_dispatcher {
            fetch_pc hex raw_fetch_instr hex queue_push bin queue_full bin queue_front_instr hex
        } $item
        set item [group {IQ - occupazione e istruzioni in attesa}]
        signals $core/u_dispatcher/u_queue {count unsigned mem hex} $item

        # La proprieta nativa della vista viene applicata dopo aver popolato i gruppi.
        foreach entry $groups {
            lassign $entry item expanded
            set_wave_prop isExpanded $expanded $item
        }
        current_scope $bench
        set_property needs_save false $config
        puts "Waveform Tomasulo: vista essenziale esteso per $view_name"
    }
}

::tomasulo_waveforms::build
