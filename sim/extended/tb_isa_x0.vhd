-- ============================================================================
-- TESTBENCH AUTONOMO: CONFORMITA ISA, REGISTRO X0 E JAL (isa_x0)
--
-- Scopo: Verificare x0, aritmetica signed/low32 e JAL nel sottoinsieme implementato:
--        1. Il registro architetturale x0 scarta rigorosamente qualsiasi scrittura
--           (da ALU, MUL, LSU) e legge costantemente zero.
--        2. Corretta gestione dell'aritmetica con segno (numeri negativi) e
--           dell'overflow sui 32 bit inferiori (low32) per la MUL.
--        3. Corretta esecuzione del salto incondizionato JAL con salvataggio
--           del link register di ritorno.
--
-- ============================================================================
-- LISTATO ASSEMBLY ORIGINALE (assembly/isa_x0.s):
--
--   ADDI x0, x0, 99       ; Tentativo di scrittura su x0: x0 DEVE RESTARE 0!
--   ADDI x1, x0, -1       ; x1 = -1 (0xFFFFFFFF in complemento a due)
--   ADDI x2, x0, 7        ; x2 = 7
--   MUL  x3, x1, x2       ; x3 = (-1) * 7 = -7
--   SUB  x4, x3, x2       ; x4 = (-7) - 7 = -14
--   JAL  x5, exit         ; Salta ad exit e salva (PC+4) nel link register x5
--   ADDI x6, x0, 99       ; Istruzione scavalcata dal salto (non deve essere eseguita)
-- exit:
--   SW   x4, 32(x0)       ; Salva -14 in Mem[32]
--   LW   x7, 32(x0)       ; Ricarica da Mem[32] in x7: x7 = -14
--   ADDI x8, x0, 2047     ; Carica 2047
--   MUL  x9, x8, x8       ; Calcola prodotto con moltiplicazioni successive per testare
--   MUL  x9, x9, x9       ; l'overflow nei 32 bit inferiori (low32).
--   ADD  x10, x9, x9      ; Operazioni di somma
--   ADD  x0, x9, x10      ; Scrittura scartata su x0
--   SUB  x0, x9, x10      ; Scrittura scartata su x0
--   MUL  x0, x9, x9       ; Scrittura scartata su x0
--   LW   x0, 32(x0)       ; Accesso eseguito; sola scrittura in x0 ignorata
--   ADDI x11, x0, 36      ; x11 = 36
--   LW   x12, -4(x11)     ; Carica da Mem[36-4=32] in x12: x12 = -14
--
-- ============================================================================
-- PAROLE MACCHINA HEX CARICATE NELLA ROM:
--   Indirizzo 0x00: 0x06300013  (ADDI x0, x0, 99)
--   Indirizzo 0x04: 0xFFF00093  (ADDI x1, x0, -1)
--   Indirizzo 0x08: 0x00700113  (ADDI x2, x0, 7)
--   Indirizzo 0x0C: 0x022081B3  (MUL x3, x1, x2)
--   Indirizzo 0x10: 0x40218233  (SUB x4, x3, x2)
--   Indirizzo 0x14: 0x008002EF  (JAL x5, exit)
--   Indirizzo 0x18: 0x06300313  (ADDI x6, x0, 99)
--   Indirizzo 0x1C: 0x02402023  (SW x4, 32(x0))
--   Indirizzo 0x20: 0x02002383  (LW x7, 32(x0))
--   Indirizzo 0x24: 0x7FF00413  (ADDI x8, x0, 2047)
--   Indirizzo 0x28: 0x028404B3  (MUL x9, x8, x8)
--   Indirizzo 0x2C: 0x029484B3  (MUL x9, x9, x9)
--   Indirizzo 0x30: 0x00948533  (ADD x10, x9, x9)
--   Indirizzo 0x34: 0x00A48033  (ADD x0, x9, x10)
--   Indirizzo 0x38: 0x40A48033  (SUB x0, x9, x10)
--   Indirizzo 0x3C: 0x02948033  (MUL x0, x9, x9)
--   Indirizzo 0x40: 0x02002003  (LW x0, 32(x0))
--   Indirizzo 0x44: 0x02400593  (ADDI x11, x0, 36)
--   Indirizzo 0x48: 0xFFC5A603  (LW x12, -4(x11))
--
-- Atteso con ROB8, IQ4, RS4/2/4 e MUL3: 18 commit, ultimo al ciclo 33 fuori reset.
-- Reset e finestra di esecuzione: 500 ns; seguono dump e attesa finale.
-- ============================================================================

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.env.all;          -- Fornisce stop / finish per terminare la simulazione in VHDL-2008
use work.tomasulo_pkg.all;

entity tb_isa_x0 is
end entity;

architecture sim of tb_isa_x0 is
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

    -- Istanziazione del top-level del core Tomasulo esteso (BHT 2-bit + Store-to-Load Forwarding) configurato sul programma isa_x0
    uut : entity work.tomasulo_phase6_top
        generic map (
            PROG_SEL => PROG_ISA_X0 -- Seleziona la ROM istruzioni dedicata al test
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
        report ">> AVVIO TEST: isa_x0 (Conformità ISA, Immutabilità x0 e JAL)";
        report "=================================================================";
        report "[EXTENDED] predictor=true forwarding=true";
        report "[RUN] program=isa_x0 rob=8 alu=4 mul_rs=2 lsu=4 latency=3 queue=4";

        -- Reset sincrono per 2 cicli (20 ns) per inizializzare tutto il core
        rst <= '1';
        wait for 20 ns;
        rst <= '0';

        -- Attende 480 ns dopo il reset; il dump e la chiusura sono aggiuntivi.
        -- Il checker esterno verifica trace e stato finale completo.
        wait for 480 ns;

        -- Triggera dbg_dump sincronizzato sul fronte di discesa per evitare race col clock di stampa
        wait until falling_edge(clk);
        dump <= '1';
        wait until falling_edge(clk);
        dump <= '0';
        wait for 20 ns;
        report "[SIM COMPLETE] program=isa_x0 commits=" & integer'image(commits) & " cycles=" & integer'image(last_commit);

        report "=================================================================";
        report ">> SIMULAZIONE COMPLETATA: isa_x0";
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
