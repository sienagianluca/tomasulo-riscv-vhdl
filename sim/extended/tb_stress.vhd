-- ============================================================================
-- TESTBENCH AUTONOMO: CARICO INTENSIVO STRESS (stress)
--
-- Scopo: Benchmark di carico intensivo: loop lungo con moltiplicazioni a catena,
--        accessi a memoria continui, contesa sul CDB e riuso ciclico dei tag
--        del ROB (da 0 a 7 ripetutamente).
--
-- ============================================================================
-- LISTATO ASSEMBLY ORIGINALE (assembly/stress.s):
--
--   ADDI x1, x0, 0        ; x1 = 0 (contatore loop)
--   ADDI x2, x0, 12       ; x2 = 12 (limite iterazioni)
--   ADDI x3, x0, -2       ; x3 = -2
-- loop:
--   MUL  x4, x3, x3       ; x4 = (-2) * (-2) = 4
--   MUL  x5, x4, x3       ; x5 = 4 * (-2) = -8 (RAW su x4)
--   ADDI x6, x1, 1        ; Istruzione indipendente (completa prima delle MUL)
--   ADD  x7, x4, x6       ; x7 = 4 + x6
--   SW   x7, 40(x0)       ; Salva in Mem[40]
--   LW   x8, 40(x0)       ; Ricarica da Mem[40]
--   ADDI x1, x1, 1        ; Incrementa contatore loop
--   BEQ  x1, x2, exit     ; Salto condizionato (11 volte non preso, poi preso all'iterazione 12)
--   JAL  x0, loop         ; Ripeti loop
-- exit:
--   SW   x8, 44(x0)       ; Store finale in Mem[44]
--
-- ============================================================================
-- PAROLE MACCHINA HEX CARICATE NELLA ROM:
--   Indirizzo 0x00: 0x00000093  (ADDI x1, x0, 0)
--   Indirizzo 0x04: 0x00C00113  (ADDI x2, x0, 12)
--   Indirizzo 0x08: 0xFFE00193  (ADDI x3, x0, -2)
--   Indirizzo 0x0C: 0x02318233  (MUL x4, x3, x3)
--   Indirizzo 0x10: 0x023202B3  (MUL x5, x4, x3)
--   Indirizzo 0x14: 0x00108313  (ADDI x6, x1, 1)
--   Indirizzo 0x18: 0x006203B3  (ADD x7, x4, x6)
--   Indirizzo 0x1C: 0x02702423  (SW x7, 40(x0))
--   Indirizzo 0x20: 0x02802403  (LW x8, 40(x0))
--   Indirizzo 0x24: 0x00108093  (ADDI x1, x1, 1)
--   Indirizzo 0x28: 0x00208463  (BEQ x1, x2, exit)
--   Indirizzo 0x2C: 0xFE1FF06F  (JAL x0, loop)
--   Indirizzo 0x30: 0x02802623  (SW x8, 44(x0))
--
-- Atteso con ROB8, IQ4, RS4/2/4 e MUL3: 111 commit, ultimo al ciclo 136 fuori reset.
-- Attende la store finale e 111 commit, con timeout; seguono dump e chiusura.
-- ============================================================================

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.env.all;          -- Fornisce stop / finish per terminare la simulazione in VHDL-2008
use work.tomasulo_pkg.all;

entity tb_stress is
    generic (TIMEOUT_CYCLES : positive := 20_000);
end entity;

architecture sim of tb_stress is
    constant EXPECTED_COMMITS : positive := 111;
    signal finished : std_logic := '0';
    -- Segnali di stimolo e controllo verso il DUT
    signal clk  : std_logic := '0'; -- Clock di simulazione
    signal rst  : std_logic := '1'; -- Reset sincrono iniziale
    signal dump : std_logic := '0'; -- Impulso finale per stampare RF e Data RAM a console

    -- Segnali di osservazione esposti dalle porte debug del processore
    signal pc, cdb_value, commit_pc, commit_value, mem_addr, mem_data, target, issue_pc : std_logic_vector(31 downto 0);
    signal cdb_tag, commit_tag, issue_tag : std_logic_vector(TAG_BITS-1 downto 0);
    signal cdb_rd, commit_rd : std_logic_vector(4 downto 0);
    signal cdb_valid, ack, reg_we, branch, mem_we, flush, issue_we : std_logic;

    -- Contatori di telemetria raccolti dal monitor
    signal cycles, commits, last_commit : natural := 0;
begin
    -- Generazione clock a 100 MHz (semiperiodo 5 ns -> periodo 10 ns)
    clk <= not clk after 5 ns;

    -- Istanziazione del top-level del core Tomasulo esteso (BHT 2-bit + Store-to-Load Forwarding) configurato sul programma stress
    uut : entity work.tomasulo_phase6_top
        generic map (
            PROG_SEL => PROG_STRESS -- Seleziona la ROM istruzioni dedicata al test
        )
        port map (
            clk                 => clk,
            rst                 => rst,
            dbg_pc              => pc,           -- PC in testa IQ; fetch PC se IQ vuota
            dbg_cdb_valid       => cdb_valid,    -- Broadcast valido sul Common Data Bus
            dbg_cdb_tag         => cdb_tag,      -- Tag ROB pubblicato sul CDB
            dbg_cdb_value       => cdb_value,    -- Valore pubblicato sul CDB
            dbg_cdb_dest        => cdb_rd,       -- Registro destinazione logico
            dbg_alu_cdb_stall   => open,         -- Non osservato nel log testbench (visibile in waveform)
            dbg_lsu_cdb_stall   => open,         -- Non osservato nel log testbench (visibile in waveform)
            dbg_commit_ack      => ack,          -- Segnale di avvenuto commit dalla testa del ROB
            dbg_commit_pc       => commit_pc,    -- PC dell'istruzione ritirata
            dbg_commit_we       => reg_we,       -- Abilitazione scrittura su Register File
            dbg_commit_tag      => commit_tag,   -- Tag ROB ritirato
            dbg_commit_rd       => commit_rd,    -- Registro scritto al commit
            dbg_commit_value    => commit_value, -- Valore scritto al commit
            dbg_commit_is_branch=> branch,       -- '1' al commit di una BEQ
            dbg_mem_we          => mem_we,       -- Abilitazione scrittura RAM (solo al commit di SW)
            dbg_mem_addr        => mem_addr,     -- Indirizzo RAM scritto
            dbg_mem_wdata       => mem_data,     -- Dato scritto in RAM
            dbg_flush           => flush,        -- Flush pipeline per misprediction BEQ
            dbg_flush_pc        => target,       -- PC di ripartenza/target branch
            dbg_issue_we        => issue_we,     -- Evento di emissione (Issue) da IQ verso ROB+RS
            dbg_issue_pc        => issue_pc,     -- PC istruzione emessa
            dbg_issue_tag       => issue_tag,    -- Tag ROB assegnato all'issue
            dbg_dump            => dump          -- Comando di stampa finale RF + RAM
        );

    -- Processo stimoli: reset, attesa del completamento con timeout e dump finale
    stimulus : process
    begin
        report "=================================================================";
        report ">> AVVIO TEST: stress (Carico intensivo su ROB, RS e CDB)";
        report "=================================================================";
        report "[EXTENDED] predictor=true forwarding=true";
        report "[RUN] program=stress" &
            " rob=" & integer'image(ROB_DEPTH) & " alu=" & integer'image(NUM_ALU_RS) &
            " mul_rs=" & integer'image(NUM_MUL_RS) & " lsu=" & integer'image(NUM_LSU_RS) &
            " latency=" & integer'image(MUL_LATENCY) & " queue=" & integer'image(QUEUE_DEPTH);

        -- Reset sincrono per 2 cicli (20 ns) per inizializzare tutto il core
        rst <= '1';
        wait for 20 ns;
        rst <= '0';

        -- La durata segue il completamento, anche variando ROB, RS o MUL.
        -- Il timeout segnala un deadlock senza produrre SIM COMPLETE.
        wait until finished = '1' for TIMEOUT_CYCLES * 10 ns;
        assert finished = '1' report "STRESS: timeout prima della store finale" severity failure;
        assert commits = EXPECTED_COMMITS report "STRESS: numero commit inatteso" severity failure;

        -- Triggera dbg_dump sincronizzato sul fronte di discesa per evitare race col clock di stampa
        wait until falling_edge(clk);
        dump <= '1';
        wait until falling_edge(clk);
        dump <= '0';
        wait for 20 ns;
        report "[SIM COMPLETE] program=stress commits=" & integer'image(commits) & " cycles=" & integer'image(last_commit);

        report "=================================================================";
        report ">> SIMULAZIONE COMPLETATA: stress";
        report ">> Cicli effettivi di lavoro: " & integer'image(last_commit);
        report ">> Commit registrati: " & integer'image(commits);
        report "=================================================================";
        stop; -- Arresta la simulazione in modo pulito
    end process;

    -- Processo monitor: stampa traccia strutturata [ISSUE], [CDB] e [COMMIT] ad ogni fronte attivo
    monitor : process(clk)
        variable cycle : positive;
        variable kind : string(1 to 6);
    begin
        if rising_edge(clk) and rst = '0' then
            cycle := cycles + 1;
            cycles <= cycle;

            -- Logga ogni istruzione emessa nel ciclo corrente
            if issue_we = '1' then
                report "[ISSUE] cycle=" & integer'image(cycle) & " pc=" & to_hstring(issue_pc) &
                    " tag=" & integer'image(to_integer(unsigned(issue_tag)));
            end if;

            -- Logga ogni broadcast completato sul Common Data Bus
            if cdb_valid = '1' then
                report "[CDB] cycle=" & integer'image(cycle) & " tag=" & integer'image(to_integer(unsigned(cdb_tag))) &
                    " val=" & integer'image(to_integer(signed(cdb_value))) & " rd=" & integer'image(to_integer(unsigned(cdb_rd)));
            end if;

            -- Logga ogni ritiro ordinato in testa al ROB classificandone la tipologia
            if ack = '1' then
                if reg_we = '1' then kind := "REG   ";
                elsif mem_we = '1' then kind := "MEM   ";
                elsif branch = '1' and commit_value(0) = '1' then kind := "FLUSH "; -- Etichetta storica FLUSH = BEQ presa; il recovery reale e nel record RECOVERY
                elsif branch = '1' then kind := "BRANCH";
                else kind := "OTHER "; end if;

                report "[COMMIT] cycle=" & integer'image(cycle) & " type=" & kind &
                    " pc=" & to_hstring(commit_pc) & " tag=" & integer'image(to_integer(unsigned(commit_tag))) &
                    " rd=" & integer'image(to_integer(unsigned(commit_rd))) &
                    " val=" & integer'image(to_integer(signed(commit_value))) &
                    " addr=" & integer'image(to_integer(unsigned(mem_addr))) & " target=" & to_hstring(target);

                commits <= commits + 1; -- Aggiorna numero totale di commit osservati
                last_commit <= cycle;   -- Memorizza il ciclo dell'ultimo commit utile

                -- La SW conclusiva deve essere il 111esimo ritiro e salvare 16.
                assert commits < EXPECTED_COMMITS report "STRESS: commit in eccesso" severity failure;
                if mem_we = '1' and unsigned(mem_addr) = 44 then
                    assert unsigned(commit_pc) = 48 report "STRESS: PC finale errato" severity failure;
                    assert to_integer(signed(mem_data)) = 16 report "STRESS: firma finale errata" severity failure;
                    assert commits + 1 = EXPECTED_COMMITS report "STRESS: commit mancanti alla store finale" severity failure;
                    finished <= '1';
                end if;
                -- Segnala esplicitamente in console gli eventi reali di misprediction recovery (flush = '1')
                if flush = '1' then
                    report "[RECOVERY] cycle=" & integer'image(cycle) & " pc=" & to_hstring(commit_pc) &
                           " target=" & to_hstring(target);
                end if;
            end if;
        end if;
    end process;

end architecture;
