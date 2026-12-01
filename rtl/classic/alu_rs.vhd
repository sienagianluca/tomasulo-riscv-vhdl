-- Reservation Stations ALU (4 entry): conservano operandi/tag pendenti, ascoltano il CDB e inviano alla ALU la prima stazione pronta.
-- Quindi un'istruzione può essere emessa anche senza avere tutti gli operandi disponibili e viene eseguita solo quando le dipendenze vengono risolte
-- La RS permette di separare il momento dell'issue dal momento dell'execute.

library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;
use work.tomasulo_pkg.all;

entity alu_rs is
    port (
        clk           : in  std_logic;                          -- Clock di sistema
        rst           : in  std_logic;                          -- Reset sincrono
        flush         : in  std_logic;                          -- Branch flush: svuota tutte le stazioni ALU speculative

        rs_full       : out std_logic;                          -- '1' se tutte le NUM_ALU_RS stazioni sono occupate (blocca l'issue)

        -- Interfaccia di Issue dal dispatcher
        issue_we      : in  std_logic;                          -- '1' per allocare l'istruzione nella prima RS libera
        issue_op      : in  alu_op_t;                           -- Operazione ALU_ADD / ALU_SUB / ALU_BEQ
        issue_rd      : in  std_logic_vector(4 downto 0);       -- Registro destinazione (solo per debug sul CDB)
        issue_tag     : in  std_logic_vector(TAG_BITS-1 downto 0); -- Tag ROB assegnato a questa istruzione
        issue_vj      : in  std_logic_vector(31 downto 0);      -- Valore operando 1 (se gia pronto)
        issue_vk      : in  std_logic_vector(31 downto 0);      -- Valore operando 2 (se gia pronto)
        issue_qj_busy : in  std_logic;                          -- '1' se vj manca e va atteso dal CDB
        issue_qj_tag  : in  std_logic_vector(TAG_BITS-1 downto 0); -- Tag ROB del produttore di vj
        issue_qk_busy : in  std_logic;                          -- '1' se vk manca e va atteso dal CDB
        issue_qk_tag  : in  std_logic_vector(TAG_BITS-1 downto 0); -- Tag ROB del produttore di vk

        -- Snoop del Common Data Bus (risveglia operandi e libera la stazione dopo la pubblicazione)
        cdb_valid     : in  std_logic;                          -- '1' quando il CDB trasporta un dato valido
        cdb_tag       : in  std_logic_vector(TAG_BITS-1 downto 0); -- Tag ROB pubblicato sul bus
        cdb_value     : in  std_logic_vector(31 downto 0);      -- Valore pubblicato sul bus

        alu_stall     : in  std_logic;                          -- '1' se l'uscita ALU e bloccata sul CDB: vieta nuovi lanci

        -- Uscita combinatoria verso l'unita ALU (letta al fronte di clock se sel_exec_valid='1')
        exec_valid    : out std_logic;                          -- '1' se una RS pronta sta entrando nella ALU
        exec_op       : out alu_op_t;                           -- Operazione selezionata
        exec_vj       : out std_logic_vector(31 downto 0);      -- Operando 1 pronto
        exec_vk       : out std_logic_vector(31 downto 0);      -- Operando 2 pronto
        exec_tag      : out std_logic_vector(TAG_BITS-1 downto 0); -- Tag ROB dell'istruzione lanciata
        exec_dest     : out std_logic_vector(4 downto 0)        -- Registro destinazione per trace
    );
end entity alu_rs;

architecture rtl of alu_rs is

    -- Struttura di una singola Reservation Station ALU
    type alu_entry_t is record -- Utilizziamo il "record" per raggrupare tutti i segnali appartenenti a una stessa istruzione.
        busy     : std_logic;                          -- '1' = stazione occupata fino al broadcast sul CDB
        in_exec  : std_logic;                          -- '1' = gia inviata alla ALU (impedisce di rilanciarla se stalla sul CDB)
        op       : alu_op_t;                           -- Tipo operazione (ADD/SUB/BEQ)
        rob_tag  : std_logic_vector(TAG_BITS-1 downto 0); -- Tag ROB proprietario di questa stazione
        vj       : std_logic_vector(31 downto 0);      -- Valore del primo operando
        vk       : std_logic_vector(31 downto 0);      -- Valore del secondo operando
        qj_busy  : std_logic;                          -- '1' = operando 1 non ancora disponibile (attende qj_tag)
        qj_tag   : std_logic_vector(TAG_BITS-1 downto 0); -- Tag ROB atteso per il primo operando
        qk_busy  : std_logic;                          -- '1' = operando 2 non ancora disponibile (attende qk_tag)
        qk_tag   : std_logic_vector(TAG_BITS-1 downto 0); -- Tag ROB atteso per il secondo operando
        dest     : std_logic_vector(4 downto 0);       -- Registro destinazione per trace/debug
    end record;

    constant EMPTY_RS : alu_entry_t := (
        busy     => '0',
        in_exec  => '0',
        op       => ALU_ADD,
        rob_tag  => (others => '0'),
        vj       => (others => '0'),
        vk       => (others => '0'),
        qj_busy  => '0',
        qj_tag   => (others => '0'),
        qk_busy  => '0',
        qk_tag   => (others => '0'),
        dest     => (others => '0')
    );

    type alu_array_t is array (0 to NUM_ALU_RS-1) of alu_entry_t; -- Banco delle 4 stazioni ALU
    signal stations : alu_array_t := (others => EMPTY_RS);

    signal free_idx       : integer range 0 to NUM_ALU_RS-1; -- Indice del primo slot libero trovato
    signal sel_exec_valid : std_logic;                       -- '1' se esiste una stazione pronta da eseguire
    signal sel_exec_idx   : integer range 0 to NUM_ALU_RS-1; -- Indice della stazione selezionata per la ALU

begin

    -- Scansione combinatoria per trovare il primo slot libero in cui inserire una nuova istruzione proveniente dal Dispatcher.
    process(stations)
        variable found_free : std_logic; -- found_free è una variabile locale che indica se durante la scansione abbiamo già trovato una RS libera.
    begin
        found_free := '0'; -- found_free viene inizializzata a 0, in modo che la ricerca della RS libera parta da RS0.
        free_idx   <= 0;

        for i in 0 to NUM_ALU_RS-1 loop
            if stations(i).busy = '0' and found_free = '0' then
                found_free := '1';
                free_idx   <= i; -- Conserva il primo indice libero
            end if;
        end loop;

        -- Se nessuno slot e libero, segnala stallo di issue al dispatcher
        rs_full <= not found_free;
    end process;

    -- Seleziona una sola RS pronta; lo stallo CDB impedisce di sovrascrivere il risultato in uscita dalla ALU.
    process(stations, alu_stall)
        variable found_ready : std_logic;
    begin
        -- Default sicuri quando nessuna istruzione puo partire
        found_ready    := '0';
        sel_exec_valid <= '0';
        sel_exec_idx   <= 0;
        exec_op        <= ALU_ADD;
        exec_vj        <= (others => '0');
        exec_vk        <= (others => '0');
        exec_tag       <= (others => '0');
        exec_dest      <= (others => '0');

        -- Se la ALU e congelata su uno stallo CDB, non lancia altre istruzioni altrimenti perderebbe il risultato in uscita. Questo è il cuore dello scheduling delle RS ALU
        -- Per essere selezionata, una RS deve soddisfare: busy=1 e in_exec = qj_busy = qk_busy = 0. Inoltre alu_stall deve essere uguale a 0 (è lo stallo del CDB dovuto all'arbitraggio)
        -- Tra tutte le RS pronte, viene scelta sempre quella con l'indice fisico più basso.
        if alu_stall = '0' then
            for i in 0 to NUM_ALU_RS-1 loop
                -- Puo partire solo se occupata, non gia lanciata (in_exec='0') e con entrambi gli operandi pronti (qj=0, qk=0)
                if stations(i).busy = '1' and stations(i).in_exec = '0' and
                   stations(i).qj_busy = '0' and stations(i).qk_busy = '0' and
                   found_ready = '0' then
                    found_ready    := '1';
                    sel_exec_valid <= '1';
                    sel_exec_idx   <= i; -- Prima stazione pronta in ordine d'indice (esecuzione fuori ordine)
                    exec_op        <= stations(i).op;
                    exec_vj        <= stations(i).vj;
                    exec_vk        <= stations(i).vk;
                    exec_tag       <= stations(i).rob_tag;
                    exec_dest      <= stations(i).dest;
                end if;
            end loop;
        end if;
    end process;

    exec_valid <= sel_exec_valid; -- Inoltra alla ALU l'abilitazione combinatoria

    -- Processo sincrono: gestisce reset/flush, avvio esecuzione, snoop CDB (wakeup e rilascio) e issue
    process(clk)
    begin
        if rising_edge(clk) then

            -- Reset e flush svuotano le RS; al recovery restano solo istruzioni piu giovani del branch
            if rst = '1' or flush = '1' then
                stations <= (others => EMPTY_RS);
            else

                -- Marca subito in_exec='1' la stazione appena lanciata nella ALU per non rilanciarla al ciclo successivo. Indica che l'operazione è già stata consegnata alla ALU.
                -- Politica conservativa: La RS rimane occupata (busy=1), poichè viene liberata solo dopo la pubblicazione sul CDB
                if sel_exec_valid = '1' then
                    stations(sel_exec_idx).in_exec <= '1';
                end if;

                for i in 0 to NUM_ALU_RS-1 loop
                    if stations(i).busy = '1' then

                        -- Il tag pubblicato sul CDB sveglia operandi in attesa oppure libera la RS che ha appena trasmesso
                        -- La RS possiede un TAG che identifica il produttore mancante. Quando sul CDB compare quel TAG, la RS acquisisce il TAG trasmesso
                        -- I controlli sono indipendenti, quindi un singolo broadcast può risvegliare entrambi i campi Q se i tag coincidono.
                        -- Il wakeup aggiorna i campi della RS al fronte di clock, quindi successivamente l'istruzione può essere selezionata e, al fronte successivo, acquisita dalla ALU
                        if cdb_valid = '1' and stations(i).in_exec = '1' and stations(i).rob_tag = cdb_tag then
                            stations(i) <= EMPTY_RS; -- Ha completato il broadcast: libera lo slot RS => azzera tutti i campi della RS (avviene al fronte di clock)
                        else
                            -- Snoop operando 1: se aspettava cdb_tag, cattura il valore e azzera qj_busy (partira dal ciclo dopo)
                            if cdb_valid = '1' and stations(i).qj_busy = '1' and stations(i).qj_tag = cdb_tag then
                                stations(i).vj      <= cdb_value;
                                stations(i).qj_busy <= '0';
                            end if;

                            -- Snoop operando 2: se aspettava cdb_tag, cattura il valore e azzera qk_busy
                            if cdb_valid = '1' and stations(i).qk_busy = '1' and stations(i).qk_tag = cdb_tag then
                                stations(i).vk      <= cdb_value;
                                stations(i).qk_busy <= '0';
                            end if;
                        end if;
                    end if;
                end loop;

                -- Allocazione di una nuova istruzione ALU/BEQ/JAL nello slot free_idx (ha valori pronti oppure tag qj/qk)
                if issue_we = '1' then
                    stations(free_idx).busy    <= '1';
                    stations(free_idx).in_exec <= '0';
                    stations(free_idx).op      <= issue_op;
                    stations(free_idx).rob_tag <= issue_tag;
                    stations(free_idx).vj      <= issue_vj;
                    stations(free_idx).vk      <= issue_vk;
                    stations(free_idx).qj_busy <= issue_qj_busy;
                    stations(free_idx).qj_tag  <= issue_qj_tag;
                    stations(free_idx).qk_busy <= issue_qk_busy;
                    stations(free_idx).qk_tag  <= issue_qk_tag;
                    stations(free_idx).dest    <= issue_rd;
                end if;
            end if;
        end if;
    end process;

end architecture rtl;
