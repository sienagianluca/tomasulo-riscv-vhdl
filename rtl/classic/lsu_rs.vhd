-- LSU, 4 stazioni: calcola gli indirizzi, completa le SW nel ROB e accetta le LW solo se autorizzate dal ROB.
-- Fra le load con base pronta sceglie la piu vecchia nel ROB, evitando il blocco da una load giovane.
-- Differenza rispetto alle altre RS: la LSU deve comunicare direttamente con il ROB prima di eseguire una load per verificare se esiste una store più vecchia collidente
-- Il ROB controlla se una load è sicura, quindi lsu_load_safe viene mandato da rob.vhd

library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;
use work.tomasulo_pkg.all;

entity lsu_rs is
    port (
        clk            : in  std_logic;                          -- Clock di sistema
        rst            : in  std_logic;                          -- Reset sincrono
        flush          : in  std_logic;                          -- Branch flush: azzera tutte le LW/SW speculative in attesa

        lsu_rs_full    : out std_logic;                          -- '1' se tutte le 4 stazioni LSU sono occupate

        -- Interfaccia di Issue dal dispatcher
        issue_we       : in  std_logic;                          -- '1' alloca nuova LW o SW
        issue_op       : in  alu_op_t;                           -- ALU_LW oppure ALU_SW
        issue_rd       : in  std_logic_vector(4 downto 0);       -- Registro destinazione per LW (0 per SW)
        issue_tag      : in  std_logic_vector(TAG_BITS-1 downto 0); -- Tag ROB dell'accesso
        issue_vj       : in  std_logic_vector(31 downto 0);      -- Registro base (rs1) se pronto
        issue_vk       : in  std_logic_vector(31 downto 0);      -- Dato da scrivere (rs2 per SW) se pronto
        issue_qj_busy  : in  std_logic;                          -- '1' se la base rs1 manca
        issue_qj_tag   : in  std_logic_vector(TAG_BITS-1 downto 0); -- Tag atteso per rs1
        issue_qk_busy  : in  std_logic;                          -- '1' se manca il dato della SW; le LW ignorano questo flag
        issue_qk_tag   : in  std_logic_vector(TAG_BITS-1 downto 0); -- Tag atteso per rs2 della SW
        issue_imm      : in  std_logic_vector(31 downto 0);      -- Offset immediato dell'indirizzo (imm_i o imm_s)

        -- Snoop sul Common Data Bus
        cdb_valid      : in  std_logic;                          -- '1' durante un broadcast sul CDB
        cdb_tag        : in  std_logic_vector(TAG_BITS-1 downto 0); -- Tag trasmesso
        cdb_value      : in  std_logic_vector(31 downto 0);      -- Valore trasmesso

        -- Disambiguazione memoria con il ROB (controlla se ci sono store piu vecchie potenzialmente collidenti)
        lsu_check_tag  : out std_logic_vector(TAG_BITS-1 downto 0); -- Tag ROB della load piu vecchia candidata
        lsu_check_addr : out std_logic_vector(31 downto 0);      -- Indirizzo effettivo della load candidata
        lsu_load_safe  : in  std_logic;                          -- '1' se il ROB garantisce assenza di store vecchie collidenti/incerte
        -- Il tag di testa permette di calcolare l'eta corretta anche dopo il wrap circolare del ROB.
        rob_head_tag   : in  std_logic_vector(TAG_BITS-1 downto 0); -- head_ptr corrente del ROB

        -- Porta di lettura asincrona verso data_mem (le store invece scrivono la RAM solo al commit del ROB)
        mem_raddr      : out std_logic_vector(31 downto 0);      -- Indirizzo della load candidata inviato alla RAM
        mem_rdata      : in  std_logic_vector(31 downto 0);      -- Parola letta combinatoriamente dalla RAM

        lsu_cdb_stall  : in  std_logic;                          -- '1' se la MUL vince il CDB: congela i registri d'uscita LSU

        -- Uscita registrata verso arbitro CDB (1 ciclo di latenza dalla selezione)
        lsu_done       : out std_logic;                          -- '1' se la LSU chiede accesso al CDB
        lsu_tag        : out std_logic_vector(TAG_BITS-1 downto 0); -- Tag ROB della LW/SW completata
        lsu_value      : out std_logic_vector(31 downto 0);      -- Dato letto dalla RAM (LW) oppure dato SW (vk)
        lsu_addr       : out std_logic_vector(31 downto 0);      -- Indirizzo calcolato (salvato dal ROB per le SW)
        lsu_dest       : out std_logic_vector(4 downto 0)        -- Registro destinazione della LW (per trace)
    );
end entity lsu_rs;

architecture rtl of lsu_rs is

    -- Singola Reservation Station della LSU (contiene anche l'offset immediato oltre a base vj e dato vk)
    type lsu_entry_t is record
        busy     : std_logic;                          -- '1' = stazione occupata
        in_exec  : std_logic;                          -- '1' = gia eseguita e in attesa di terminare il broadcast CDB
        is_store : std_logic;                          -- '1' = Store (SW), '0' = Load (LW). La load deve conoscere il registro base, mentre la store deve conoscere sia il registro base sia il dato da scrivere
        rob_tag  : std_logic_vector(TAG_BITS-1 downto 0); -- Tag ROB
        vj       : std_logic_vector(31 downto 0);      -- Indirizzo base (rs1)
        vk       : std_logic_vector(31 downto 0);      -- Valore da salvare (usato solo da SW). Non viene usato da LW, poichè "non ha rs2"
        qj_busy  : std_logic;                          -- '1' = base mancante
        qj_tag   : std_logic_vector(TAG_BITS-1 downto 0); -- Tag produttore della base
        qk_busy  : std_logic;                          -- '1' = dato della SW mancante
        qk_tag   : std_logic_vector(TAG_BITS-1 downto 0); -- Tag produttore del dato SW
        offset   : std_logic_vector(31 downto 0);      -- Offset immediato sommato a vj per avere l'indirizzo effettivo
        dest     : std_logic_vector(4 downto 0);       -- Registro destinazione della LW
    end record;

    constant EMPTY_LSU_RS : lsu_entry_t := (
        busy     => '0',
        in_exec  => '0',
        is_store => '0',
        rob_tag  => (others => '0'),
        vj       => (others => '0'),
        vk       => (others => '0'),
        qj_busy  => '0',
        qj_tag   => (others => '0'),
        qk_busy  => '0',
        qk_tag   => (others => '0'),
        offset   => (others => '0'),
        dest     => (others => '0')
    );

    type lsu_array_t is array (0 to NUM_LSU_RS-1) of lsu_entry_t; -- Banco delle 4 stazioni LSU
    signal stations : lsu_array_t := (others => EMPTY_LSU_RS);

    signal free_idx       : integer range 0 to NUM_LSU_RS-1; -- Primo slot libero

    -- Segnali combinatori dell'istruzione LSU selezionata in questo ciclo
    signal sel_exec_valid : std_logic;
    signal sel_exec_idx   : integer range 0 to NUM_LSU_RS-1;
    signal sel_exec_tag   : std_logic_vector(TAG_BITS-1 downto 0);
    signal sel_exec_val   : std_logic_vector(31 downto 0);
    signal sel_exec_addr  : std_logic_vector(31 downto 0);
    signal sel_exec_dest  : std_logic_vector(4 downto 0);

begin

    -- Primo processo combinatorio (logica identica studiata nelle altre RS)
    -- Trova il primo slot libero in cui allocare una nuova LW/SW
    process(stations)
        variable found_free : std_logic;
    begin
        found_free := '0';
        free_idx   <= 0;

        for i in 0 to NUM_LSU_RS-1 loop
            if stations(i).busy = '0' and found_free = '0' then
                found_free := '1';
                free_idx   <= i;
            end if;
        end loop;

        lsu_rs_full <= not found_free; -- Se '1', il dispatcher sospende l'issue di LW/SW
    end process;

    -- Logica combinatoria di selezione:
    -- 1) Individua la LW piu vecchia con indirizzo pronto e la sottopone al ROB tramite (lsu_check_tag, lsu_check_addr).
    -- 2) Se il CDB non e stallato, lancia prioritariamente una SW pronta (che pubblica solo sul ROB senza toccare RAM),
    --    oppure la LW piu vecchia se autorizzata da lsu_load_safe='1'.
    process(all)
        variable cand_lw_found : std_logic;
        variable cand_lw_idx   : integer range 0 to NUM_LSU_RS-1;
        variable cand_lw_addr  : std_logic_vector(31 downto 0);
        variable found_exec    : std_logic;
        variable age           : integer range 0 to ROB_DEPTH-1;
        variable oldest_age    : integer range 0 to ROB_DEPTH;
        variable sw_addr       : std_logic_vector(31 downto 0);
    begin
        cand_lw_found  := '0';
        oldest_age     := ROB_DEPTH; -- Inizializza al valore massimo (distanza dalla testa del ROB)
        cand_lw_idx    := 0;
        cand_lw_addr   := (others => '0');
        lsu_check_tag  <= (others => '0');
        lsu_check_addr <= (others => '0');

        found_exec     := '0';
        sel_exec_valid <= '0';
        sel_exec_idx   <= 0;
        sel_exec_tag   <= (others => '0');
        sel_exec_val   <= (others => '0');
        sel_exec_addr  <= (others => '0');
        sel_exec_dest  <= (others => '0');
        mem_raddr      <= (others => '0');

        -- Sceglie la LW piu vecchia nel ROB (non la prima per indice RS): una load giovane bloccata da una store non deve mai impedire a una load piu vecchia di partire e sbloccare l'intera catena (anti-deadlock).
        -- Le condizioni per avere una load candidata sono: busy = 1, in_exec = is_store = qj_busy = 0
        -- La sottrazione age = (rob_tag - rob_head_tag) gestisce automaticamente il wrap-around circolare. Un valore di age più piccolo indica un'istruzione più vecchia.
        for i in 0 to NUM_LSU_RS-1 loop
            if stations(i).busy = '1' and stations(i).in_exec = '0' and
               stations(i).is_store = '0' and stations(i).qj_busy = '0' then
                age := to_integer(unsigned(stations(i).rob_tag) - unsigned(rob_head_tag));
                if age < oldest_age then
                    oldest_age     := age;
                    cand_lw_found  := '1';
                    cand_lw_idx    := i;
                    cand_lw_addr   := std_logic_vector(signed(stations(i).vj) + signed(stations(i).offset)); -- Una volta individuata la load candidata, il codice somma il registro base e l'immediato
                    lsu_check_tag  <= stations(i).rob_tag; -- Invia tag e indirizzo al ROB per il controllo store precedenti
                    lsu_check_addr <= cand_lw_addr;
                end if;
            end if;
        end loop;

        mem_raddr <= cand_lw_addr; -- Presenta subito l'indirizzo alla RAM asincrona per avere mem_rdata nello stesso ciclo

        
        -- La LSU cerca prima una store pronta. Se esistono più store pront, sceglie quella con indice RS fisico più basso
        if lsu_cdb_stall = '0' then -- Lancia un'operazione solo se l'uscita LSU non e congelata da uno stallo CDB

            -- Priorita alle SW pronte (base vj e dato vk disponibili): calcolano addr e lo inviano al ROB (non scrivono RAM!)
            for i in 0 to NUM_LSU_RS-1 loop
                if stations(i).busy = '1' and stations(i).in_exec = '0' and
                   stations(i).is_store = '1' and
                   stations(i).qj_busy = '0' and stations(i).qk_busy = '0' and
                   found_exec = '0' then
                    found_exec     := '1';
                    sw_addr        := std_logic_vector(signed(stations(i).vj) + signed(stations(i).offset));
                    sel_exec_valid <= '1';
                    sel_exec_idx   <= i;
                    sel_exec_tag   <= stations(i).rob_tag;
                    sel_exec_val   <= stations(i).vk;      -- Valore da salvare nel ROB (target sara sw_addr)
                    sel_exec_addr  <= sw_addr;
                    sel_exec_dest  <= (others => '0');     -- SW non scrive alcun registro
                end if;
            end loop;

            -- Se nessuna SW è partita, lancia la LW candidata purché il ROB la dichiari sicura (lsu_load_safe='1')
            if found_exec = '0' and cand_lw_found = '1' and lsu_load_safe = '1' then
                found_exec     := '1';
                sel_exec_valid <= '1';
                sel_exec_idx   <= cand_lw_idx;
                sel_exec_tag   <= stations(cand_lw_idx).rob_tag;
                sel_exec_val   <= mem_rdata;               -- Dato gia letto dalla RAM asincrona
                sel_exec_addr  <= cand_lw_addr;
                sel_exec_dest  <= stations(cand_lw_idx).dest;
            end if;
        end if;
    end process;

    -- Processo sincrono: registra il risultato LSU verso il CDB, aggiorna snoop/rilascio e alloca nuove istruzioni
    process(clk)
    begin
        if rising_edge(clk) then

            if rst = '1' or flush = '1' then
                stations  <= (others => EMPTY_LSU_RS);
                lsu_done  <= '0';
                lsu_tag   <= (others => '0');
                lsu_value <= (others => '0');
                lsu_addr  <= (others => '0');
                lsu_dest  <= (others => '0');
            else

                -- Aggiorna il registro di uscita solo se non e congelato dalla priorita superiore della MUL sul CDB
                if lsu_cdb_stall = '0' then
                    lsu_done  <= sel_exec_valid;
                    lsu_tag   <= sel_exec_tag;
                    lsu_value <= sel_exec_val;
                    lsu_addr  <= sel_exec_addr;
                    lsu_dest  <= sel_exec_dest;
                end if;

                -- Solo simulazione: rileva accessi fuori dai 128 byte o non allineati a 4 byte (verifica che l'indirizzo sia multiplo di 4)
                -- synthesis translate_off
                if sel_exec_valid = '1' then
                    assert unsigned(sel_exec_addr) < 128 and sel_exec_addr(1 downto 0) = "00" 
                        report "Accesso LSU fuori RAM o non allineato" severity failure;
                end if;
                -- synthesis translate_on

                -- Evita che l'istruzione appena lanciata venga selezionata di nuovo mentre attende il CDB. Quindi la stazione rimane occupata, ma viene marcata come "già avviata"
                if sel_exec_valid = '1' then
                    stations(sel_exec_idx).in_exec <= '1';
                end if;

                for i in 0 to NUM_LSU_RS-1 loop
                    if stations(i).busy = '1' then

                        -- Ascolto CDB: libera la stazione se è il suo turno di pubblicazione, altrimenti aggiorna vj/vk in attesa
                        if cdb_valid = '1' and stations(i).in_exec = '1' and stations(i).rob_tag = cdb_tag then
                            stations(i) <= EMPTY_LSU_RS;
                        else
                            if cdb_valid = '1' and stations(i).qj_busy = '1' and stations(i).qj_tag = cdb_tag then
                                stations(i).vj      <= cdb_value;
                                stations(i).qj_busy <= '0';
                            end if;

                            if cdb_valid = '1' and stations(i).qk_busy = '1' and stations(i).qk_tag = cdb_tag then
                                stations(i).vk      <= cdb_value;
                                stations(i).qk_busy <= '0';
                            end if;
                        end if;
                    end if;
                end loop;

                -- SW usa base vj e dato vk; LW usa soltanto vj e ignora qk_busy.
                if issue_we = '1' then
                    stations(free_idx).busy     <= '1';
                    stations(free_idx).in_exec  <= '0';
                    if issue_op = ALU_SW then
                        stations(free_idx).is_store <= '1';
                    else
                        stations(free_idx).is_store <= '0';
                    end if;
                    stations(free_idx).rob_tag  <= issue_tag;
                    stations(free_idx).vj       <= issue_vj;
                    stations(free_idx).vk       <= issue_vk;
                    stations(free_idx).qj_busy  <= issue_qj_busy;
                    stations(free_idx).qj_tag   <= issue_qj_tag;
                    stations(free_idx).qk_busy  <= issue_qk_busy;
                    stations(free_idx).qk_tag   <= issue_qk_tag;
                    stations(free_idx).offset   <= issue_imm;
                    stations(free_idx).dest     <= issue_rd;
                end if;
            end if;
        end if;
    end process;

end architecture rtl;
