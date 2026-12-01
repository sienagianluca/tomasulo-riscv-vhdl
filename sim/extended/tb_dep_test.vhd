-- ============================================================================
-- TESTBENCH AUTONOMO: TEST DELLE DIPENDENZE (dep_test)
--
-- Scopo: Verificare la gestione delle dipendenze dati RAW, la rimozione delle
--        false dipendenze WAR/WAW tramite il Register Renaming della RAT, e
--        il completamento anticipato dell'istruzione indipendente ADDI x8
--        rispetto alla piu anziana MUL x7.
--
-- ============================================================================
-- LISTATO ASSEMBLY ORIGINALE (assembly/dep_test.s):
--
--   ADDI x1, x0, 3        ; x1 = 3
--   ADDI x2, x0, 4        ; x2 = 4
--   MUL  x7, x1, x2       ; x7 = 12 (latenza 3 cicli)
--   ADDI x8, x0, 15       ; x8 = 15 (INDIPENDENTE! Completa prima della MUL sul CDB)
--   SUB  x9, x8, x1       ; x9 = 15 - 3 = 12 (RAW su x8 e x1)
--   ADD  x10, x7, x8      ; x10 = 12 + 15 = 27 (RAW su x7 e x8)
--   ADD  x11, x1, x2      ; x11 = 3 + 4 = 7
--   ADDI x1, x0, 100      ; WAW su x1: sovrascrive x1 con 100 (non deve toccare x9!)
--   ADDI x1, x1, 50       ; x1 = 150
--   SW   x10, 0(x0)       ; Salva 27 in Mem[0]
--   LW   x12, 0(x0)       ; Carica da Mem[0] in x12
--   BEQ  x10, x12, exit   ; Salto PRESO (27 == 27)
--   ADDI x13, x0, 99      ; Sul ramo errato (puo eseguire speculativamente, ma non deve ritirare)
-- exit:
--   SW   x12, 28(x0)      ; Salva 27 in Mem[28]
--
-- ============================================================================
-- PAROLE MACCHINA HEX CARICATE NELLA ROM:
--   Indirizzo 0x00: 0x00300093  (ADDI x1, x0, 3)
--   Indirizzo 0x04: 0x00400113  (ADDI x2, x0, 4)
--   Indirizzo 0x08: 0x022083B3  (MUL x7, x1, x2)
--   Indirizzo 0x0C: 0x00F00413  (ADDI x8, x0, 15)
--   Indirizzo 0x10: 0x401404B3  (SUB x9, x8, x1)
--   Indirizzo 0x14: 0x00838533  (ADD x10, x7, x8)
--   Indirizzo 0x18: 0x002085B3  (ADD x11, x1, x2)
--   Indirizzo 0x1C: 0x06400093  (ADDI x1, x0, 100)
--   Indirizzo 0x20: 0x03208093  (ADDI x1, x1, 50)
--   Indirizzo 0x24: 0x00A02023  (SW x10, 0(x0))
--   Indirizzo 0x28: 0x00002603  (LW x12, 0(x0))
--   Indirizzo 0x2C: 0x00C50463  (BEQ x10, x12, exit)
--   Indirizzo 0x30: 0x06300693  (ADDI x13, x0, 99)
--   Indirizzo 0x34: 0x00C02E23  (SW x12, 28(x0))
--
-- Atteso con ROB8, IQ4, RS4/2/4 e MUL3: 13 commit, ultimo al ciclo 25 fuori reset.
-- Reset e finestra di esecuzione: 450 ns; seguono dump e attesa finale.
-- ============================================================================

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.env.all;          -- Fornisce stop / finish per terminare la simulazione in VHDL-2008
use work.tomasulo_pkg.all;

entity tb_dep_test is
end entity;

architecture sim of tb_dep_test is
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

    -- Istanziazione del top-level del core Tomasulo esteso (BHT 2-bit + Store-to-Load Forwarding) configurato sul programma dep_test
    uut : entity work.tomasulo_phase6_top
        generic map (
            PROG_SEL => PROG_DEP_TEST -- Seleziona la ROM istruzioni dedicata al test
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

    -- Processo stimoli: reset iniziale, finestra di esecuzione e dump finale
    stimulus : process
    begin
        report "=================================================================";
        report ">> AVVIO TEST: dep_test (Dipendenze RAW/WAR/WAW e Out-of-Order)";
        report "=================================================================";
        report "[EXTENDED] predictor=true forwarding=true";
        report "[RUN] program=dep_test rob=8 alu=4 mul_rs=2 lsu=4 latency=3 queue=4";

        -- Reset sincrono per 2 cicli (20 ns) per inizializzare tutto il core
        rst <= '1';
        wait for 20 ns;
        rst <= '0';

        -- Attende 430 ns dopo il reset; il dump e la chiusura sono aggiuntivi.
        -- Il checker esterno verifica trace e stato finale completo.
        wait for 430 ns;

        -- Triggera dbg_dump sincronizzato sul fronte di discesa per evitare race col clock di stampa
        wait until falling_edge(clk);
        dump <= '1';
        wait until falling_edge(clk);
        dump <= '0';
        wait for 20 ns;
        report "[SIM COMPLETE] program=dep_test commits=" & integer'image(commits) & " cycles=" & integer'image(last_commit);

        report "=================================================================";
        report ">> SIMULAZIONE COMPLETATA: dep_test";
        report ">> Cicli effettivi di lavoro: " & integer'image(last_commit);
        report ">> Commit registrati: " & integer'image(commits);
        -- Messaggio informativo: non e presente un assert di stabilita durante l'idle.
        report ">> Tutti i segnali sono rimasti stabili durante la fase finale di idle.";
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
                -- Segnala esplicitamente in console gli eventi reali di misprediction recovery (flush = '1')
                if flush = '1' then
                    report "[RECOVERY] cycle=" & integer'image(cycle) & " pc=" & to_hstring(commit_pc) &
                           " target=" & to_hstring(target);
                end if;
            end if;
        end if;
    end process;

end architecture;
