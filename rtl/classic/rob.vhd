-- Reorder Buffer (ROB) circolare da 8 entry: allocazione in ordine (tail) e commit in ordine (head); risultati via CDB.
-- RF e RAM cambiano solo al commit; la RAT rinomina all'issue. Una BEQ presa in testa annulla il lavoro giovane.
-- commit_we = head_ready e -is_branch e -is_store e rd diverso da 0

library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;
use work.tomasulo_pkg.all;

entity rob is
    port (
        clk              : in  std_logic;                          -- Clock di sistema
        rst              : in  std_logic;                          -- Reset sincrono

        -- Interfaccia di allocazione (Issue dal dispatcher su tail_ptr)
        rob_full         : out std_logic;                          -- '1' se tutte le 8 entry sono occupate
        alloc_rob_tag    : out std_logic_vector(TAG_BITS-1 downto 0); -- Tag associato al prossimo slot libero (tail_ptr)
        issue_we         : in  std_logic;                          -- '1' per allocare una nuova voce in coda al ROB
        issue_pc         : in  std_logic_vector(31 downto 0);      -- PC dell'istruzione emessa (per trace e debug)
        issue_rd         : in  std_logic_vector(4 downto 0);       -- Registro destinazione (0 per SW e BEQ)
        issue_is_branch  : in  std_logic;                          -- '1' se BEQ (puo scatenare flush al commit se presa)
        issue_is_store   : in  std_logic;                          -- '1' se SW (abilita scrittura RAM al commit)
        issue_target     : in  std_logic_vector(31 downto 0);      -- Per BEQ: indirizzo salto (PC+imm_b); sovrascritto da cdb_addr per SW

        -- Lettura operandi speculativi gia calcolati nel ROB (interrogata dal dispatcher se RAT dice busy='1')
        rs1_rob_tag      : in  std_logic_vector(TAG_BITS-1 downto 0); -- Tag ROB del produttore di rs1
        rs1_rob_ready    : out std_logic;                          -- '1' se il valore nel ROB e gia disponibile
        rs1_rob_value    : out std_logic_vector(31 downto 0);      -- Risultato associato a rs1_rob_tag
        rs2_rob_tag      : in  std_logic_vector(TAG_BITS-1 downto 0); -- Tag ROB del produttore di rs2
        rs2_rob_ready    : out std_logic;                          -- '1' se il valore nel ROB e gia disponibile
        rs2_rob_value    : out std_logic_vector(31 downto 0);      -- Risultato associato a rs2_rob_tag

        -- Ingresso dal Common Data Bus: rende 'ready' la voce corrispondente (non modifica ancora RF/RAM!)
        cdb_valid        : in  std_logic;                          -- '1' se il CDB sta trasmettendo
        cdb_tag          : in  std_logic_vector(TAG_BITS-1 downto 0); -- Tag della voce completata
        cdb_value        : in  std_logic_vector(31 downto 0);      -- Risultato (o dato per SW, o 1/0 per BEQ)
        cdb_addr         : in  std_logic_vector(31 downto 0);      -- Indirizzo calcolato dalla LSU (salvato in target per SW)

        -- Controllo disambiguazione memoria per le Load della LSU (politica conservativa classica)
        lsu_check_tag    : in  std_logic_vector(TAG_BITS-1 downto 0); -- Tag della load candidata
        lsu_check_addr   : in  std_logic_vector(31 downto 0);      -- Indirizzo della load candidata
        lsu_load_safe    : out std_logic;                          -- '1' se tutte le SW precedenti sono pronte e a indirizzi diversi

        -- Uscite di Commit ordinato verso Register File, RAT, RAM e debug/trace
        commit_ack       : out std_logic;                          -- '1' ogni volta che la testa del ROB fa commit
        commit_we        : out std_logic;                          -- '1' scrive su RF e libera RAT (no BEQ, no SW, no x0)
        commit_pc        : out std_logic_vector(31 downto 0);      -- PC dell'istruzione ritirata
        commit_rd        : out std_logic_vector(4 downto 0);       -- Registro scritto al commit
        commit_value     : out std_logic_vector(31 downto 0);      -- Valore consolidato nel RF
        commit_tag       : out std_logic_vector(TAG_BITS-1 downto 0); -- Tag di testa (usato da RAT e come rob_head_tag nella LSU)
        commit_is_branch : out std_logic;                          -- '1' al commit di una BEQ

        commit_mem_we    : out std_logic;                          -- '1' abilita la scrittura effettiva in RAM (solo al commit di SW)
        commit_mem_addr  : out std_logic_vector(31 downto 0);      -- Indirizzo RAM per la SW
        commit_mem_wdata : out std_logic_vector(31 downto 0);      -- Dato RAM per la SW

        -- Recovery su misprediction BEQ
        flush_out        : out std_logic;                          -- '1' al recovery di una BEQ presa: scarta lo stato speculativo
        flush_pc_out     : out std_logic_vector(31 downto 0)       -- Nuovo PC (target del salto) per il dispatcher
    );
end entity rob;

architecture rtl of rob is

    -- Singola riga del Reorder Buffer: unisce stato di completamento, tipo istruzione, risultati e indirizzo salto/store
    type rob_entry_t is record
        busy      : std_logic;                          -- '1' = voce attiva in attesa di completamento o commit
        ready     : std_logic;                          -- '1' = risultato (e addr per SW) gia arrivato dal CDB
        is_branch : std_logic;                          -- '1' = BEQ
        is_store  : std_logic;                          -- '1' = SW
        pc        : std_logic_vector(31 downto 0);      -- PC dell'istruzione (per trace e ILA)
        rd        : std_logic_vector(4 downto 0);       -- Registro destinazione
        value     : std_logic_vector(31 downto 0);      -- Risultato operazione / dato SW / bit 0 = esito BEQ
        target    : std_logic_vector(31 downto 0);      -- Target branch (da issue) oppure indirizzo RAM (da cdb_addr se SW)
    end record;

    constant EMPTY_ROB_ENTRY : rob_entry_t := (
        busy      => '0',
        ready     => '0',
        is_branch => '0',
        is_store  => '0',
        pc        => (others => '0'),
        rd        => (others => '0'),
        value     => (others => '0'),
        target    => (others => '0')
    );

    type rob_array_t is array (0 to ROB_DEPTH-1) of rob_entry_t; -- Tabella circolare da 8 entry
    signal rob_table : rob_array_t := (others => EMPTY_ROB_ENTRY);

    signal head_ptr   : unsigned(TAG_BITS-1 downto 0) := (others => '0'); -- Puntatore all'istruzione piu vecchia (prossima al commit)
    signal tail_ptr   : unsigned(TAG_BITS-1 downto 0) := (others => '0'); -- Puntatore al prossimo slot libero (Issue)
    signal count      : integer range 0 to ROB_DEPTH := 0;                -- Numero esatto di voci attive (distingue vuoto/pieno)

    signal head_ready : std_logic; -- '1' quando l'istruzione in testa e occupata ed ha completato sul CDB
    signal do_reg_we  : std_logic; -- '1' abilita scrittura su Register File
    signal do_mem_we  : std_logic; -- '1' abilita scrittura su RAM dati
    signal do_flush   : std_logic; -- '1' scatena il flush globale al commit di una BEQ presa

begin
    -- Asserzioni statiche di validita sui parametri di tomasulo_pkg
    assert ROB_DEPTH >= 2 and ROB_DEPTH = 2**TAG_BITS
        report "ROB_DEPTH deve essere una potenza di due >= 2" severity failure;
    assert NUM_ALU_RS > 0 and NUM_MUL_RS > 0 and NUM_LSU_RS > 0 and MUL_LATENCY > 0 and QUEUE_DEPTH > 0
        report "Dimensioni e latenze devono essere positive" severity failure;

    rob_full      <= '1' when count = ROB_DEPTH else '0'; -- ROB pieno: blocca ulteriore issue
    
    alloc_rob_tag <= std_logic_vector(tail_ptr);          -- Espone al dispatcher il tag che verra allocato in coda

    -- Condizione di commit in ordine: la sola voce in testa puo ritirare e solo se ready='1'
    head_ready    <= '1' when (rob_table(to_integer(head_ptr)).busy = '1' and
                               rob_table(to_integer(head_ptr)).ready = '1')
                         else '0';

    -- Scrittura registro al commit (esclusi branch, store e x0)
    do_reg_we     <= '1' when (head_ready = '1' and
                               rob_table(to_integer(head_ptr)).is_branch = '0' and
                               rob_table(to_integer(head_ptr)).is_store = '0' and
                               unsigned(rob_table(to_integer(head_ptr)).rd) /= 0)
                         else '0';

    -- Scrittura RAM al commit: solo quando una store raggiunge la testa pronta (nessuna scrittura speculativa)
    do_mem_we     <= '1' when (head_ready = '1' and
                               rob_table(to_integer(head_ptr)).is_store = '1')
                         else '0';

    -- Flush su misprediction (predizione statica Not-Taken): scatta SOLO se in testa c'e una BEQ con value(0)='1' (Presa)
    -- Le istruzioni precedenti sono gia consolidate; il flush scarta solo lo stato speculativo.
    do_flush      <= '1' when (head_ready = '1' and
                               rob_table(to_integer(head_ptr)).is_branch = '1' and
                               rob_table(to_integer(head_ptr)).value(0) = '1')
                         else '0';

    -- Pilotaggio uscite di commit verso RF, RAT, RAM e segnali di debug
    commit_ack       <= head_ready;
    commit_we        <= do_reg_we;
    commit_pc        <= rob_table(to_integer(head_ptr)).pc;
    commit_rd        <= rob_table(to_integer(head_ptr)).rd;
    commit_value     <= rob_table(to_integer(head_ptr)).value;
    commit_tag       <= std_logic_vector(head_ptr); -- Esposto anche alla LSU come rob_head_tag
    commit_is_branch <= '1' when (head_ready = '1' and rob_table(to_integer(head_ptr)).is_branch = '1') else '0';

    commit_mem_we    <= do_mem_we;
    commit_mem_addr  <= rob_table(to_integer(head_ptr)).target; -- Indirizzo effettivo della SW salvato al CDB
    commit_mem_wdata <= rob_table(to_integer(head_ptr)).value;  -- Dato della SW salvato al CDB

    flush_out        <= do_flush;
    flush_pc_out     <= rob_table(to_integer(head_ptr)).target; -- Target PC+imm_b della BEQ presa

    -- Lettura combinatoria asincrona per il dispatcher (valori gia completati nel ROB in attesa di commit)
    -- Sono 2 porte poichè il Dispatcher può aver bisogno consultare 2 entry ROB diverse. 
    rs1_rob_ready <= rob_table(to_integer(unsigned(rs1_rob_tag))).ready;
    rs1_rob_value <= rob_table(to_integer(unsigned(rs1_rob_tag))).value;

    rs2_rob_ready <= rob_table(to_integer(unsigned(rs2_rob_tag))).ready;
    rs2_rob_value <= rob_table(to_integer(unsigned(rs2_rob_tag))).value;

    -- Processo combinatorio di disambiguazione per le Load (politica conservativa):
    -- Una LW (lsu_check_tag) puo leggere la RAM solo se NESSUNA SW piu vecchia di lei ha indirizzo sconosciuto o uguale a lsu_check_addr
    process(rob_table, head_ptr, lsu_check_tag, lsu_check_addr)
        variable head_v      : integer;
        variable check_tag_v : integer;
        variable is_older    : boolean;
        variable safe        : std_logic;
    begin
        head_v      := to_integer(head_ptr);
        check_tag_v := to_integer(unsigned(lsu_check_tag));
        safe        := '1'; -- Sicura finche non trova una SW precedente bloccante

        for i in 0 to ROB_DEPTH-1 loop
            if rob_table(i).busy = '1' and rob_table(i).is_store = '1' then
                -- Determina se l'entry i precede lsu_check_tag nel buffer circolare gestendo il wrap dei puntatori
                if head_v <= check_tag_v then
                    is_older := (i >= head_v and i < check_tag_v);
                else
                    is_older := (i >= head_v or i < check_tag_v);
                end if;

                if is_older then
                    if rob_table(i).ready = '0' then
                        -- Store precedente con indirizzo/dato ignoto: potrebbe scrivere allo stesso addr -> blocca la load
                        safe := '0';
                    elsif rob_table(i).target = lsu_check_addr then
                        -- Store precedente con stesso indirizzo: la load attende che la store committi in RAM
                        safe := '0';
                    end if;
                end if;
            end if;
        end loop;

        lsu_load_safe <= safe;
    end process;

    -- Processo sincrono: gestisce flush globale, completamento via CDB, ritiro in testa e allocazione in coda
    process(clk)
        variable next_count : integer range 0 to ROB_DEPTH;
        variable cdb_idx    : integer range 0 to ROB_DEPTH-1;
        variable head_idx   : integer range 0 to ROB_DEPTH-1;
        variable tail_idx   : integer range 0 to ROB_DEPTH-1;
    begin
        if rising_edge(clk) then

            -- Il flush ritira la BEQ e scarta le voci giovani; il reset svuota comunque il ROB
            if rst = '1' or do_flush = '1' then
                rob_table <= (others => EMPTY_ROB_ENTRY);
                head_ptr  <= (others => '0');
                tail_ptr  <= (others => '0');
                count     <= 0;
            else
                next_count := count;
                head_idx   := to_integer(head_ptr);
                tail_idx   := to_integer(tail_ptr);
                cdb_idx    := to_integer(unsigned(cdb_tag));

                
            -- Il ROB gestisce 3 eventi potenzialmente contemporanei, ma hanno entry differenti    
                -- Completamento via CDB: rende pronta l'entry, ma NON aggiorna ancora RF o RAM (attende il commit!)
                if cdb_valid = '1' then
                    if rob_table(cdb_idx).busy = '1' then
                        rob_table(cdb_idx).value <= cdb_value;
                        if rob_table(cdb_idx).is_store = '1' then
                            -- Per la store salva in 'target' l'indirizzo RAM calcolato dalla LSU
                            rob_table(cdb_idx).target <= cdb_addr;
                        end if;
                        rob_table(cdb_idx).ready <= '1'; -- Ora la voce puo essere letta come bypass e aspetta di diventare head_ptr
                    end if;
                end if;

                -- Commit in testa: libera lo slot piu vecchio e avanza head_ptr; 
                if head_ready = '1' then
                    rob_table(head_idx) <= EMPTY_ROB_ENTRY; -- la Entry viene liberata
                    head_ptr            <= head_ptr + 1; -- Wrap automatico
                    next_count          := next_count - 1; -- Il numero di istruzioni presenti nel ROB diminuisce di uno
                end if;

                -- Allocazione in coda (Issue): associa PC, registro rd, tipo e target al tag tail_ptr
                if issue_we = '1' then
                    rob_table(tail_idx).busy      <= '1';
                    rob_table(tail_idx).ready     <= '0';
                    rob_table(tail_idx).is_branch <= issue_is_branch;
                    rob_table(tail_idx).is_store  <= issue_is_store;
                    rob_table(tail_idx).pc        <= issue_pc;
                    rob_table(tail_idx).rd        <= issue_rd;
                    rob_table(tail_idx).value     <= (others => '0');
                    rob_table(tail_idx).target    <= issue_target;
                    tail_ptr                      <= tail_ptr + 1; -- Wrap automatico su 3 bit (0..7)
                    next_count                    := next_count + 1;
                end if;

                count <= next_count;
            end if;
        end if;
    end process;

    -- Trace testuale dei commit per la verifica nei testbench RTL (ignorata in sintesi FPGA)
    -- pragma synthesis_off
    rob_commit_trace_proc : process(clk)
    begin
        if rising_edge(clk) then
            if rst = '0' and head_ready = '1' then
                if do_reg_we = '1' then
                    report "[ROB TRACE] COMMIT REG: PC=0x" & to_hstring(unsigned(rob_table(to_integer(head_ptr)).pc)) &
                           " | rd=x" & integer'image(to_integer(unsigned(rob_table(to_integer(head_ptr)).rd))) &
                           " | val=" & integer'image(to_integer(signed(rob_table(to_integer(head_ptr)).value)))
                           severity note;
                elsif do_mem_we = '1' then
                    report "[ROB TRACE] COMMIT MEM: PC=0x" & to_hstring(unsigned(rob_table(to_integer(head_ptr)).pc)) &
                           " | addr=" & integer'image(to_integer(unsigned(rob_table(to_integer(head_ptr)).target))) &
                           " | val=" & integer'image(to_integer(signed(rob_table(to_integer(head_ptr)).value)))
                           severity note;
                elsif do_flush = '1' then
                    report "[ROB TRACE] FLUSH (BEQ Mispredict): PC=0x" & to_hstring(unsigned(rob_table(to_integer(head_ptr)).pc)) &
                           " | redirect target=0x" & to_hstring(unsigned(rob_table(to_integer(head_ptr)).target))
                           severity note;
                elsif rob_table(to_integer(head_ptr)).is_branch = '1' then
                    report "[ROB TRACE] COMMIT BRANCH: PC=0x" & to_hstring(unsigned(rob_table(to_integer(head_ptr)).pc)) &
                           " | BEQ Not-Taken"
                           severity note;
                else
                    report "[ROB TRACE] COMMIT OTHER: PC=0x" & to_hstring(unsigned(rob_table(to_integer(head_ptr)).pc)) &
                           " | rd=x" & integer'image(to_integer(unsigned(rob_table(to_integer(head_ptr)).rd)))
                           severity note;
                end if;
            end if;
        end if;
    end process;
    -- pragma synthesis_on

end architecture rtl;
