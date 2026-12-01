-- Supporto condiviso dei sei testbench: stimoli, monitor e controlli identici.
-- La priorita e il numero di iterazioni sono fissati dal testbench selezionato.
-- Stress ULTRA: stesso loop di stress.s, limite predefinito di 1000 iterazioni.
-- ITERATIONS=12 permette un confronto omogeneo con il test originale.
-- 9*N+3 commit utili; Mem[40]=Mem[44]=N+4. Clock funzionale 10 ns.
-- Ogni fronte utile stampa i segnali necessari al golden per misurare gli stalli
-- direttamente da simulate.log, separando risorse, IQ vuota e recovery.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.env.all;
use work.tomasulo_pkg.all;

entity banco_stress_ultra is
    generic (ITERATIONS : positive range 1 to 2047; CDB_POLICY : natural range 0 to 5);
end entity;

architecture sim of banco_stress_ultra is
    function bit_number(value : std_logic) return natural is
    begin
        assert value='0' or value='1' report "Telemetria: segnale non binario" severity failure;
        if value='1' then return 1; else return 0; end if;
    end function;
    function program_name(n : positive) return string is
    begin
        if n=12 then return "stress"; else return "stress_ultra"; end if;
    end function;
    constant RUN_PROGRAM : string := program_name(ITERATIONS);
    constant EXPECTED_COMMITS : positive := 9*ITERATIONS+3;
    signal clk : std_logic := '0';
    signal rst : std_logic := '1';
    signal dump : std_logic := '0';
    signal finished : std_logic := '0';
    signal pc, cdb_value, commit_pc, commit_value, mem_addr, mem_data, target, issue_pc : std_logic_vector(31 downto 0);
    signal cdb_tag, commit_tag, issue_tag : std_logic_vector(TAG_BITS-1 downto 0);
    signal cdb_rd, commit_rd : std_logic_vector(4 downto 0);
    signal cdb_valid, ack, reg_we, branch, mem_we, flush, issue_we, alu_stall, lsu_stall, mul_stall : std_logic;
    signal cycles, commits, last_commit, iterations_done : natural := 0;
    signal mul_stall_cycles, alu_stall_cycles, lsu_stall_cycles, issue_idle_cycles : natural := 0;
    signal max_commit_gap, flush_count : natural := 0;
    signal iq_empty, valid_instr, can_issue, rob_full : std_logic;
begin
    clk <= not clk after 5 ns;
    uut : entity work.tomasulo_phase6_top
        generic map (PROG_SEL => PROG_STRESS, STRESS_ITERATIONS => ITERATIONS, CDB_POLICY => CDB_POLICY)
        port map (
            clk                 => clk,
            rst                 => rst,
            dbg_pc              => pc,
            dbg_cdb_valid       => cdb_valid,
            dbg_cdb_tag         => cdb_tag,
            dbg_cdb_value       => cdb_value,
            dbg_cdb_dest        => cdb_rd,
            dbg_alu_cdb_stall   => alu_stall,
            dbg_mul_cdb_stall    => mul_stall,
            dbg_lsu_cdb_stall   => lsu_stall,
            dbg_commit_ack      => ack,
            dbg_commit_pc       => commit_pc,
            dbg_commit_we       => reg_we,
            dbg_commit_tag      => commit_tag,
            dbg_commit_rd       => commit_rd,
            dbg_commit_value    => commit_value,
            dbg_commit_is_branch=> branch,
            dbg_mem_we          => mem_we,
            dbg_mem_addr        => mem_addr,
            dbg_mem_wdata       => mem_data,
            dbg_flush           => flush,
            dbg_flush_pc        => target,
            dbg_issue_we        => issue_we,
            dbg_issue_pc        => issue_pc,
            dbg_issue_tag       => issue_tag,
            dbg_iq_empty        => iq_empty,
            dbg_valid_instr     => valid_instr,
            dbg_can_issue       => can_issue,
            dbg_rob_full        => rob_full,
            dbg_dump            => dump
        );

    stimulus : process
    begin
        report "[ARBITRATION] policy=" & integer'image(CDB_POLICY);
        report "[RUN] program=" & RUN_PROGRAM &
            " rob=" & integer'image(ROB_DEPTH) & " alu=" & integer'image(NUM_ALU_RS) &
            " mul_rs=" & integer'image(NUM_MUL_RS) & " lsu=" & integer'image(NUM_LSU_RS) &
            " latency=" & integer'image(MUL_LATENCY) & " queue=" & integer'image(QUEUE_DEPTH);
        report "[MEASUREMENTS] format=1 clock_ns=10";
        wait for 20 ns;
        rst <= '0';
        -- Timeout proporzionale al lavoro: un deadlock non produce un falso PASS.
        wait until finished='1' for (100*ITERATIONS+200)*10 ns;
        assert finished='1' report "ULTRA: timeout prima della store finale" severity failure;
        assert commits=EXPECTED_COMMITS report "ULTRA: numero commit inatteso" severity failure;
        assert iterations_done=ITERATIONS report "ULTRA: numero iterazioni inatteso" severity failure;
        wait until falling_edge(clk); dump <= '1';
        wait until falling_edge(clk); dump <= '0';
        wait for 20 ns;
        report "[MUL TELEMETRY] stalls=" & integer'image(mul_stall_cycles);
        report "[TELEMETRY] iterations=" & integer'image(iterations_done) &
            " alu_cdb_stall=" & integer'image(alu_stall_cycles) &
            " lsu_cdb_stall=" & integer'image(lsu_stall_cycles) &
            " no_issue=" & integer'image(issue_idle_cycles) &
            " max_no_commit=" & integer'image(max_commit_gap) &
            " flushes=" & integer'image(flush_count);
        report "[SIM COMPLETE] program=" & RUN_PROGRAM & " commits=" & integer'image(commits) & " cycles=" & integer'image(last_commit);
        stop;
        wait;
    end process;

    monitor : process(clk)
        variable cycle : positive;
        variable kind : string(1 to 6);
        variable commit_gap : natural := 0;
        variable next_iteration : positive;
    begin
        if rising_edge(clk) and rst='0' and finished='0' then
            cycle := cycles+1; cycles <= cycle;
            -- Campionamento prima degli aggiornamenti del fronte, come per issue/CDB/commit.
            report "[SAMPLE] cycle=" & integer'image(cycle) &
                " empty=" & integer'image(bit_number(iq_empty)) &
                " valid=" & integer'image(bit_number(valid_instr)) &
                " can_issue=" & integer'image(bit_number(can_issue)) &
                " rob_full=" & integer'image(bit_number(rob_full)) &
                " alu=" & integer'image(bit_number(alu_stall)) &
                " mul=" & integer'image(bit_number(mul_stall)) &
                " lsu=" & integer'image(bit_number(lsu_stall));
            if mul_stall='1' then mul_stall_cycles <= mul_stall_cycles+1; end if;
            if alu_stall='1' then alu_stall_cycles <= alu_stall_cycles+1; end if;
            if lsu_stall='1' then lsu_stall_cycles <= lsu_stall_cycles+1; end if;
            if issue_we='0' then issue_idle_cycles <= issue_idle_cycles+1; end if;
            if flush='1' then flush_count <= flush_count+1; end if;
            if ack='0' then
                commit_gap := commit_gap+1;
                if commit_gap>max_commit_gap then max_commit_gap <= commit_gap; end if;
            else commit_gap := 0;
            end if;
            if issue_we='1' then
                report "[ISSUE] cycle=" & integer'image(cycle) & " pc=" & to_hstring(issue_pc) & " tag=" & integer'image(to_integer(unsigned(issue_tag)));
            end if;
            if cdb_valid='1' then
                report "[CDB] cycle=" & integer'image(cycle) & " tag=" & integer'image(to_integer(unsigned(cdb_tag))) &
                    " val=" & integer'image(to_integer(signed(cdb_value))) & " rd=" & integer'image(to_integer(unsigned(cdb_rd)));
            end if;
            if ack='1' then
                if reg_we='1' then kind := "REG   ";
                elsif mem_we='1' then kind := "MEM   ";
                elsif flush='1' then kind := "FLUSH ";
                elsif branch='1' then kind := "BRANCH";
                else kind := "OTHER "; end if;
                report "[COMMIT] cycle=" & integer'image(cycle) & " type=" & kind &
                    " pc=" & to_hstring(commit_pc) & " tag=" & integer'image(to_integer(unsigned(commit_tag))) &
                    " rd=" & integer'image(to_integer(unsigned(commit_rd))) & " val=" & integer'image(to_integer(signed(commit_value))) &
                    " addr=" & integer'image(to_integer(unsigned(mem_addr))) & " target=" & to_hstring(target);
                commits <= commits+1; last_commit <= cycle;
                if mem_we='1' and unsigned(mem_addr)=40 then
                    next_iteration := iterations_done+1;
                    assert to_integer(signed(mem_data))=next_iteration+4 report "ULTRA: firma intermedia errata" severity failure;
                    iterations_done <= next_iteration;
                    if next_iteration=1 or next_iteration=10 or next_iteration=100 or next_iteration=ITERATIONS then
                        report "[PROGRESS] iteration=" & integer'image(next_iteration) & " cycle=" & integer'image(cycle);
                    end if;
                end if;
                if mem_we='1' and unsigned(mem_addr)=44 then
                    assert unsigned(commit_pc)=48 report "ULTRA: PC finale errato" severity failure;
                    assert to_integer(signed(mem_data))=ITERATIONS+4 report "ULTRA: firma finale errata" severity failure;
                    assert iterations_done=ITERATIONS report "ULTRA: uscita anticipata dal loop" severity failure;
                    assert commits+1=EXPECTED_COMMITS report "ULTRA: commit mancanti o in eccesso" severity failure;
                    finished <= '1';
                end if;
            end if;
        end if;
    end process;
end architecture;
