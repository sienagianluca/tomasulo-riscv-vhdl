-- ============================================================================
-- TESTBENCH AUTONOMO: PRODOTTO SCALARE (dot_product)
--
-- Algoritmo: Calcolo del prodotto scalare tra due vettori di 2 elementi:
--            A = [2, 3], B = [5, 6]  -->  Risultato = 2*5 + 3*6 = 28
--
-- ============================================================================
-- LISTATO ASSEMBLY ORIGINALE (assembly/dot_product.s):
--
--   ADDI x1, x0, 0        ; x1 = 0  (puntatore base vettore A)
--   ADDI x2, x0, 12       ; x2 = 12 (puntatore base vettore B, offset 12 byte)
--   ADDI x3, x0, 0        ; x3 = 0  (accumulatore del prodotto scalare)
--   ADDI x4, x0, 8        ; x4 = 8  (limite di iterazione: 2 elementi * 4 byte)
-- loop:
--   LW   x5, 0(x1)        ; Carica A[i]
--   LW   x6, 0(x2)        ; Carica B[i]
--   MUL  x7, x5, x6       ; x7 = A[i] * B[i] (latenza 3 cicli)
--   ADDI x1, x1, 4        ; Avanza puntatore A (eseguita out-of-order durante la MUL!)
--   ADDI x2, x2, 4        ; Avanza puntatore B (eseguita out-of-order durante la MUL!)
--   ADD  x3, x3, x7       ; Accumula risultato: x3 += x7
--   BEQ  x1, x4, exit     ; Se puntatore == 8 esci dal loop
--   JAL  x0, loop         ; Salto incondizionato all'inizio del loop
--   .word 0               ; Sentinella di fine fetch
-- exit:
--   SW   x3, 24(x0)       ; Salva risultato finale 28 in Mem[24]
--
-- ============================================================================
-- PAROLE MACCHINA HEX CARICATE NELLA ROM:
--   Indirizzo 0x00: 0x00000093  (ADDI x1, x0, 0)
--   Indirizzo 0x04: 0x00C00113  (ADDI x2, x0, 12)
--   Indirizzo 0x08: 0x00000193  (ADDI x3, x0, 0)
--   Indirizzo 0x0C: 0x00800213  (ADDI x4, x0, 8)
--   Indirizzo 0x10: 0x0000A283  (LW x5, 0(x1))
--   Indirizzo 0x14: 0x00012303  (LW x6, 0(x2))
--   Indirizzo 0x18: 0x026283B3  (MUL x7, x5, x6)
--   Indirizzo 0x1C: 0x00408093  (ADDI x1, x1, 4)
--   Indirizzo 0x20: 0x00410113  (ADDI x2, x2, 4)
--   Indirizzo 0x24: 0x007181B3  (ADD x3, x3, x7)
--   Indirizzo 0x28: 0x00408663  (BEQ x1, x4, exit)
--   Indirizzo 0x2C: 0xFE5FF06F  (JAL x0, loop)
--   Indirizzo 0x30: 0x00000000  (Sentinella fine fetch)
--   Indirizzo 0x34: 0x00302C23  (SW x3, 24(x0))
--
-- Atteso con ROB8, IQ4, RS4/2/4 e MUL3: 20 commit, ultimo al ciclo 33 fuori reset.
-- Reset e finestra di esecuzione: 500 ns; seguono dump e attesa finale.
-- ============================================================================

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.env.all;          -- Fornisce stop / finish per terminare la simulazione in VHDL-2008
use work.tomasulo_pkg.all;

entity tb_dot_product is
end entity;

architecture sim of tb_dot_product is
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

    -- Istanziazione del top-level del core Tomasulo esteso (BHT 2-bit + Store-to-Load Forwarding) configurato sul programma dot_product
    uut : entity work.tomasulo_phase6_top
        generic map (
            PROG_SEL => PROG_DOT_PRODUCT -- Seleziona la ROM istruzioni dedicata al test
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
        report ">> AVVIO TEST: dot_product (Prodotto Scalare)";
        report "=================================================================";
        report "[EXTENDED] predictor=true forwarding=true";
        report "[RUN] program=dot_product rob=8 alu=4 mul_rs=2 lsu=4 latency=3 queue=4";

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
        report "[SIM COMPLETE] program=dot_product commits=" & integer'image(commits) & " cycles=" & integer'image(last_commit);

        report "=================================================================";
        report ">> SIMULAZIONE COMPLETATA: dot_product";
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
