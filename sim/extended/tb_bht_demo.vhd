-- Demo esclusiva dell'esteso: BHT addestrata su 11 ritorni presi, poi uscita NT.
-- Assembly: assembly/bht_demo.s. Nessuna LW: nessun vantaggio da forwarding.
-- BHT_ENABLED=false ripete lo stesso test con predizione statica not-taken.
-- Il monitor verifica ogni commit; il golden verifica anche tutti i dati RF/RAM.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.env.all;
use work.tomasulo_pkg.all;

entity tb_bht_demo is
    generic (
        BHT_ENABLED : boolean := true;
        TIMEOUT_CYCLES : positive := 2000
    );
end entity;

architecture sim of tb_bht_demo is
    constant ITERATIONS : positive := 12;
    constant EXPECTED_COMMITS : positive := 4*ITERATIONS+7;
    signal clk : std_logic := '0';
    signal rst : std_logic := '1';
    signal dump, finished : std_logic := '0';
    signal pc, cdb_value, commit_pc, commit_value, mem_addr, mem_data, target, issue_pc : std_logic_vector(31 downto 0);
    signal cdb_tag, commit_tag, issue_tag : std_logic_vector(TAG_BITS-1 downto 0);
    signal cdb_rd, commit_rd : std_logic_vector(4 downto 0);
    signal cdb_valid, ack, reg_we, branch, mem_we, flush, issue_we : std_logic;
    signal cycles, commits, last_commit : natural := 0;
    signal branch_count, taken_count, flush_count, predicted_taken_branches : natural := 0;
    signal nt_to_t_misses, t_to_nt_misses : natural := 0;

    type kind_t is (REG_KIND, MEM_KIND, BRANCH_KIND, OTHER_KIND);
    type expected_t is record
        pc, rd : natural;
        value : integer;
        kind : kind_t;
        address : natural;
    end record;
    type trace_t is array (0 to EXPECTED_COMMITS-1) of expected_t;
    function make_expected return trace_t is
        variable result : trace_t;
        variable n : natural := 0;
        procedure append(pc, rd : natural; value : integer; kind : kind_t; address : natural := 0) is
        begin
            result(n) := (pc, rd, value, kind, address);
            n := n+1;
        end procedure;
    begin
        append(16#00#, 1, 0, REG_KIND);
        append(16#04#, 2, ITERATIONS, REG_KIND);
        append(16#08#, 3, 0, REG_KIND);
        for i in 1 to ITERATIONS loop
            append(16#0C#, 1, i, REG_KIND);
            append(16#10#, 4, 3*i, REG_KIND);
            if i = ITERATIONS then
                append(16#14#, 0, 1, BRANCH_KIND, 16#28#);
                append(16#28#, 3, 1, REG_KIND);
                append(16#2C#, 0, 16#30#, OTHER_KIND);
                append(16#18#, 0, 0, BRANCH_KIND, 16#1C#);
            else
                append(16#14#, 0, 0, BRANCH_KIND, 16#18#);
                append(16#18#, 0, 1, BRANCH_KIND, 16#0C#);
            end if;
        end loop;
        append(16#1C#, 0, ITERATIONS, MEM_KIND, 48);
        append(16#20#, 0, 3*ITERATIONS, MEM_KIND, 52);
        assert n = EXPECTED_COMMITS report "BHT: trace attesa incompleta" severity failure;
        return result;
    end function;
    constant EXPECTED : trace_t := make_expected;
begin
    clk <= not clk after 5 ns;

    uut : entity work.tomasulo_phase6_top
        generic map (PROG_SEL => PROG_BHT_DEMO, BHT_ENABLED => BHT_ENABLED)
        port map (
            clk => clk, rst => rst, dbg_pc => pc,
            dbg_cdb_valid => cdb_valid, dbg_cdb_tag => cdb_tag,
            dbg_cdb_value => cdb_value, dbg_cdb_dest => cdb_rd,
            dbg_alu_cdb_stall => open, dbg_lsu_cdb_stall => open,
            dbg_commit_ack => ack, dbg_commit_pc => commit_pc,
            dbg_commit_we => reg_we, dbg_commit_tag => commit_tag,
            dbg_commit_rd => commit_rd, dbg_commit_value => commit_value,
            dbg_commit_is_branch => branch,
            dbg_mem_we => mem_we, dbg_mem_addr => mem_addr, dbg_mem_wdata => mem_data,
            dbg_flush => flush, dbg_flush_pc => target,
            dbg_issue_we => issue_we, dbg_issue_pc => issue_pc, dbg_issue_tag => issue_tag,
            dbg_dump => dump
        );

    stimulus : process
    begin
        report "[EXTENDED] predictor=" & boolean'image(BHT_ENABLED) & " forwarding=" & boolean'image(ENABLE_FORWARDING);
        report "[RUN] program=bht_demo rob=" & integer'image(ROB_DEPTH) &
            " alu=" & integer'image(NUM_ALU_RS) & " mul_rs=" & integer'image(NUM_MUL_RS) &
            " lsu=" & integer'image(NUM_LSU_RS) & " latency=" & integer'image(MUL_LATENCY) &
            " queue=" & integer'image(QUEUE_DEPTH);
        wait for 20 ns;
        rst <= '0';
        wait until finished = '1' for TIMEOUT_CYCLES * 10 ns;
        assert finished = '1' report "BHT: timeout prima della firma finale" severity failure;
        assert commits = EXPECTED_COMMITS and branch_count = 2*ITERATIONS and taken_count = ITERATIONS
            report "BHT: conteggi architetturali errati" severity failure;
        if BHT_ENABLED then
            assert predicted_taken_branches > 0 and flush_count < ITERATIONS
                report "BHT: nessun beneficio osservato rispetto ai 12 miss statici" severity failure;
            assert t_to_nt_misses > 0 and nt_to_t_misses > 0
                report "BHT: mancata copertura dei due versi di recovery" severity failure;
        else
            assert predicted_taken_branches = 0 and flush_count = ITERATIONS and t_to_nt_misses = 0
                report "BHT: riferimento statico non coerente con not-taken" severity failure;
        end if;
        wait until falling_edge(clk); dump <= '1';
        wait until falling_edge(clk); dump <= '0';
        wait for 20 ns;
        report "[BHT RESULTS] enabled=" & boolean'image(BHT_ENABLED) &
            " branches=" & integer'image(branch_count) & " taken=" & integer'image(taken_count) &
            " predicted_taken=" & integer'image(predicted_taken_branches) &
            " misses=" & integer'image(flush_count) &
            " nt_to_t=" & integer'image(nt_to_t_misses) & " t_to_nt=" & integer'image(t_to_nt_misses);
        report "[SIM COMPLETE] program=bht_demo commits=" & integer'image(commits) &
            " cycles=" & integer'image(last_commit);
        stop;
        wait;
    end process;

    monitor : process(clk)
        variable cycle : positive;
        variable kind : string(1 to 6);
        variable e : expected_t;
    begin
        if rising_edge(clk) and rst = '0' and finished = '0' then
            cycle := cycles+1;
            cycles <= cycle;
            if issue_we = '1' then
                report "[ISSUE] cycle=" & integer'image(cycle) & " pc=" & to_hstring(issue_pc) &
                    " tag=" & integer'image(to_integer(unsigned(issue_tag)));
            end if;
            if cdb_valid = '1' then
                report "[CDB] cycle=" & integer'image(cycle) & " tag=" & integer'image(to_integer(unsigned(cdb_tag))) &
                    " val=" & integer'image(to_integer(signed(cdb_value))) & " rd=" & integer'image(to_integer(unsigned(cdb_rd)));
            end if;
            if ack = '1' then
                assert commits < EXPECTED_COMMITS report "BHT: commit in eccesso" severity failure;
                e := EXPECTED(commits);
                assert to_integer(unsigned(commit_pc)) = e.pc and to_integer(unsigned(commit_rd)) = e.rd and
                       to_integer(signed(commit_value)) = e.value
                    report "BHT: PC/rd/valore errati al commit " & integer'image(commits+1) severity failure;
                case e.kind is
                    when REG_KIND =>
                        assert reg_we = '1' and mem_we = '0' and branch = '0'
                            report "BHT: tipo commit REG errato" severity failure;
                    when MEM_KIND =>
                        assert reg_we = '0' and mem_we = '1' and branch = '0' and
                               to_integer(unsigned(mem_addr)) = e.address and
                               to_integer(signed(mem_data)) = e.value
                            report "BHT: firma RAM o tipo store errati" severity failure;
                    when BRANCH_KIND =>
                        assert branch = '1' and reg_we = '0' and mem_we = '0'
                            report "BHT: tipo commit BEQ errato" severity failure;
                    when OTHER_KIND =>
                        assert reg_we = '0' and mem_we = '0' and branch = '0'
                            report "BHT: JAL x0 deve ritirare senza scrivere RF" severity failure;
                end case;
                if reg_we = '1' then kind := "REG   ";
                elsif mem_we = '1' then kind := "MEM   ";
                elsif branch = '1' and commit_value(0) = '1' then kind := "FLUSH ";
                elsif branch = '1' then kind := "BRANCH";
                else kind := "OTHER "; end if;
                -- FLUSH nella trace storica indica BEQ presa; RECOVERY e' il vero annullamento.
                report "[COMMIT] cycle=" & integer'image(cycle) & " type=" & kind &
                    " pc=" & to_hstring(commit_pc) & " tag=" & integer'image(to_integer(unsigned(commit_tag))) &
                    " rd=" & integer'image(to_integer(unsigned(commit_rd))) &
                    " val=" & integer'image(to_integer(signed(commit_value))) &
                    " addr=" & integer'image(to_integer(unsigned(mem_addr))) & " target=" & to_hstring(target);
                commits <= commits+1;
                last_commit <= cycle;
                if branch = '1' then
                    branch_count <= branch_count+1;
                    if commit_value(0) = '1' then taken_count <= taken_count+1; end if;
                    -- Dal confronto del ROB: predizione = esito XOR misprediction.
                    if commit_value(0) /= flush then predicted_taken_branches <= predicted_taken_branches+1; end if;
                end if;
                if flush = '1' then
                    assert branch = '1' and to_integer(unsigned(target)) = e.address
                        report "BHT: recovery o PC di ripartenza errati" severity failure;
                    flush_count <= flush_count+1;
                    if commit_value(0) = '1' then nt_to_t_misses <= nt_to_t_misses+1;
                    else t_to_nt_misses <= t_to_nt_misses+1; end if;
                    report "[RECOVERY] cycle=" & integer'image(cycle) & " pc=" & to_hstring(commit_pc) &
                        " target=" & to_hstring(target);
                end if;
                if commits+1 = EXPECTED_COMMITS then finished <= '1'; end if;
            end if;
        end if;
    end process;
end architecture;
