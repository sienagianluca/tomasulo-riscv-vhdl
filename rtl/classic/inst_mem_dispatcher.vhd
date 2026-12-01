-- Blocco combinato Fetch + Instruction Queue (IQ4) + Decode + Dispatcher/Issue in ordine.
-- Preleva dalla ROM, accoda in IQ4 (risolvendo subito i JAL) ed emette al massimo 1 istruzione/ciclo se ROB e RS target hanno spazio.
-- Questo file gestisce l'ingresso delle istruzioni nel processore OoO, ma non contiene alcuna logica di esecuzione o commit. Quindi implementa il front-end del nostro Tomasulo.

-- Fetch: legge la parola macchina dalla ROM tramite il pC
-- IQ: Conserva PC e istruzione finchè il dispatch non può emettere (ROB pieno o RS target piena)
-- Decode: Riconosce l'istruzione e determina quale FU utilizzare
-- Dispatcher/Issue: Controlla le risorse, risolve gli operandi e autorizza l'allocazione nel ROB e nelle RS. Se non ci sono risorse disponibili, l'istruzione resta in testa alla IQ.

library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;
use work.tomasulo_pkg.all;
use work.programs_pkg.all;

entity inst_mem_dispatcher is
    generic (
        PROG_SEL : prog_sel_t := PROG_DOT_PRODUCT; -- Programma selezionato di default dai testbench
        STRESS_ITERATIONS : positive range 1 to 2047 := 12 -- Solo il limite del loop stress; default originale
    );
    port (
        clk             : in  std_logic;                          -- Clock di sistema
        rst             : in  std_logic;                          -- Reset sincrono (riporta PC a 0x00)
        flush           : in  std_logic;                          -- Flush dal ROB su BEQ presa: svuota IQ e redireziona PC
        flush_pc        : in  std_logic_vector(31 downto 0);      -- Indirizzo target a cui saltare dopo il flush

        -- Segnali di backpressure dalle strutture di coda (se pieno, l'issue stalla)
        -- Questi segnali verificano se è possibile emettere l'istruzione
        alu_rs_full     : in  std_logic;                          -- '1' se le 4 RS ALU sono piene
        mul_rs_full     : in  std_logic;                          -- '1' se le 2 RS MUL sono piene
        lsu_rs_full     : in  std_logic;                          -- '1' se le 4 RS LSU sono piene
        rob_full        : in  std_logic;                          -- '1' se il ROB (8 entry) e pieno
        alloc_rob_tag   : in  std_logic_vector(TAG_BITS-1 downto 0); -- Prossimo tag libero (tail_ptr del ROB)

        -- Lettura valori speculativi gia calcolati ma ancora nel ROB (non ancora al commit nel RF)
        -- Questi segnali permettono l'allocazione e la lettura di risultati pendenti
        rs1_rob_tag     : out std_logic_vector(TAG_BITS-1 downto 0); -- Tag produttore di rs1 (preso dalla RAT)
        rs1_rob_ready   : in  std_logic;                          -- '1' se quel tag ha gia il risultato pronto nel ROB
        rs1_rob_value   : in  std_logic_vector(31 downto 0);      -- Valore di rs1 pronto nel ROB
        rs2_rob_tag     : out std_logic_vector(TAG_BITS-1 downto 0); -- Tag produttore di rs2 (preso dalla RAT)
        rs2_rob_ready   : in  std_logic;                          -- '1' se quel tag ha gia il risultato pronto nel ROB
        rs2_rob_value   : in  std_logic_vector(31 downto 0);      -- Valore di rs2 pronto nel ROB

        -- Lettura valori architetturali definitivi dal Register File
        -- Questi segnali permettono l'allocazione e la lettura di risultati definitivi (risultati architetturali)
        rf_rs1_addr     : out std_logic_vector(4 downto 0);       -- Indice rs1
        rf_rs1_data     : in  std_logic_vector(31 downto 0);      -- Dato architetturale di rs1
        rf_rs2_addr     : out std_logic_vector(4 downto 0);       -- Indice rs2
        rf_rs2_data     : in  std_logic_vector(31 downto 0);      -- Dato architetturale di rs2

        -- Interrogazione RAT per sapere se rs1 o rs2 dipendono da un'istruzione in volo
        --Questi segnali permettono di individuare i produttori più recenti
        rat_rs1_addr    : out std_logic_vector(4 downto 0);       -- Indice rs1
        rat_rs1_busy    : in  std_logic;                          -- '1' se rs1 e rinominato nel ROB
        rat_rs1_tag     : in  std_logic_vector(TAG_BITS-1 downto 0); -- Tag ROB che produrra rs1
        rat_rs2_addr    : out std_logic_vector(4 downto 0);       -- Indice rs2
        rat_rs2_busy    : in  std_logic;                          -- '1' se rs2 e rinominato nel ROB
        rat_rs2_tag     : in  std_logic_vector(TAG_BITS-1 downto 0); -- Tag ROB che produrra rs2

        -- Snoop sul CDB al momento stesso dell'Issue
        cdb_valid       : in  std_logic;                          -- '1' se c'e un broadcast CDB attivo
        cdb_tag         : in  std_logic_vector(TAG_BITS-1 downto 0); -- Tag sul bus CDB
        cdb_value       : in  std_logic_vector(31 downto 0);      -- Valore sul bus CDB

        -- Abilitazioni di scrittura (solo una RS + il ROB ricevono l'istruzione emessa)
        -- Questi segnali autorizzano le allocazioni
        issue_alu_we    : out std_logic;                          -- '1' scrive in alu_rs
        issue_mul_we    : out std_logic;                          -- '1' scrive in mul_rs
        issue_lsu_we    : out std_logic;                          -- '1' scrive in lsu_rs
        issue_rob_we    : out std_logic;                          -- '1' alloca una voce nel ROB e aggiorna la RAT

        -- Pacchetto metadati e operandi inviato a ROB e RS selezionata.
        -- Questi segnali contengono tutte le informazioni necessarie per eseguire l'istruzione
        issue_pc        : out std_logic_vector(31 downto 0);      -- PC dell'istruzione emessa
        issue_op        : out alu_op_t;                           -- Operazione codificata (ALU_*)
        issue_rd        : out std_logic_vector(4 downto 0);       -- Registro destinazione (0 per SW e BEQ)
        issue_tag       : out std_logic_vector(TAG_BITS-1 downto 0); -- Tag ROB assegnato (uguale ad alloc_rob_tag)
        issue_is_branch : out std_logic;                          -- '1' se BEQ (per controllo flush al commit)
        issue_is_store  : out std_logic;                          -- '1' se SW (scrittura RAM differita al commit)
        issue_target    : out std_logic_vector(31 downto 0);      -- Target salto BEQ (PC + imm_b) salvato nel ROB
        issue_imm       : out std_logic_vector(31 downto 0);      -- Offset memoria per LW/SW passato alla LSU
        issue_vj        : out std_logic_vector(31 downto 0);      -- Valore operando 1 (o PC per JAL)
        issue_vk        : out std_logic_vector(31 downto 0);      -- Valore operando 2 (o imm_i per ADDI, o 4 per JAL)
        issue_qj_busy   : out std_logic;                          -- '1' se la RS deve attendere issue_qj_tag
        issue_qj_tag    : out std_logic_vector(TAG_BITS-1 downto 0); -- Tag ROB mancante per operando 1
        issue_qk_busy   : out std_logic;                          -- '1' se la RS deve attendere issue_qk_tag
        issue_qk_tag    : out std_logic_vector(TAG_BITS-1 downto 0); -- Tag ROB mancante per operando 2

        pc_out          : out std_logic_vector(31 downto 0);      -- PC di debug (testa IQ oppure fetch_pc se vuota)
        program_select  : in prog_sel_t := PROG_SEL               -- Selettore runtime della ROM (usato dalla ZedBoard)
    );
end entity inst_mem_dispatcher;

architecture rtl of inst_mem_dispatcher is

    -- Dichiarazione componente della coda istruzioni IQ4
    component instruction_queue is
        generic (
            DEPTH : integer := QUEUE_DEPTH
        );
        port (
            clk         : in  std_logic;
            rst         : in  std_logic;
            flush       : in  std_logic;
            push        : in  std_logic;
            push_pc     : in  std_logic_vector(31 downto 0);
            push_instr  : in  std_logic_vector(31 downto 0);
            pop         : in  std_logic;
            empty       : out std_logic;
            full        : out std_logic;
            front_pc    : out std_logic_vector(31 downto 0);
            front_instr : out std_logic_vector(31 downto 0)
        );
    end component;

    -- Segnali dello stadio di Fetch (a monte della IQ)
    signal fetch_pc         : unsigned(31 downto 0) := (others => '0'); -- Program Counter corrente del Fetch
    signal raw_fetch_instr  : std_logic_vector(31 downto 0);            -- Parola letta dalla ROM all'indirizzo fetch_pc
    signal fetch_valid      : std_logic;                                -- '1' se raw_fetch_instr != 0 (non sentinella)
    signal raw_opcode       : std_logic_vector(6 downto 0);             -- Opcode grezzo per riconoscere subito JAL in fetch
    signal raw_imm_j        : std_logic_vector(20 downto 0);            -- Immediato J-type grezzo (20 bit + '0' finale)
    signal fetch_imm_j      : std_logic_vector(31 downto 0);            -- Offset JAL esteso a segno a 32 bit

    -- Segnali di interfaccia verso la IQ4
    signal queue_push       : std_logic;
    signal queue_push_pc    : std_logic_vector(31 downto 0);
    signal queue_push_instr : std_logic_vector(31 downto 0);
    signal queue_pop        : std_logic;
    signal queue_empty      : std_logic;
    signal queue_full       : std_logic;
    signal queue_front_pc   : std_logic_vector(31 downto 0);
    signal queue_front_instr: std_logic_vector(31 downto 0);

    -- Segnali dello stadio Decode/Issue (a valle della IQ)
    signal instr            : std_logic_vector(31 downto 0); -- Istruzione in testa alla coda da emettere
    signal dec_issue_pc     : unsigned(31 downto 0);         -- PC corrispondente all'istruzione in testa

    -- Campi standard dell'istruzione RISC-V a 32 bit
    signal opcode           : std_logic_vector(6 downto 0);
    signal rd               : std_logic_vector(4 downto 0);
    signal funct3           : std_logic_vector(2 downto 0);
    signal rs1              : std_logic_vector(4 downto 0);
    signal rs2              : std_logic_vector(4 downto 0);
    signal funct7           : std_logic_vector(6 downto 0);

    -- Campi immediati grezzi (formati I, S, B) ed estesi con segno a 32 bit
    signal raw_imm_i        : std_logic_vector(11 downto 0);
    signal raw_imm_s        : std_logic_vector(11 downto 0);
    signal raw_imm_b        : std_logic_vector(12 downto 0);

    signal imm_i            : std_logic_vector(31 downto 0);
    signal imm_s            : std_logic_vector(31 downto 0);
    signal imm_b            : std_logic_vector(31 downto 0);

    -- Segnali di controllo prodotti dal decoder
    signal valid_instr      : std_logic; -- '1' se istruzione appartenente al sottoinsieme supportato
    signal is_mul_op        : std_logic; -- '1' se destinata a mul_rs
    signal is_lsu_op        : std_logic; -- '1' se LW/SW destinata a lsu_rs
    signal is_store_op      : std_logic; -- '1' se SW
    signal is_branch        : std_logic; -- '1' se BEQ (predizione statica Not-Taken nel classico)
    signal is_jal           : std_logic; -- '1' se JAL (calcola PC+4 in ALU ma il salto e gia risolto in fetch)
    signal use_imm          : std_logic; -- '1' se ADDI (secondo operando preso da imm_i invece di rs2)
    signal decoded_op       : alu_op_t;  -- Codice operazione interno
    signal can_issue        : std_logic; -- '1' quando l'istruzione puo essere emessa e tolta dalla IQ

begin

    -- Lettura ROM combinatoria: evita alias dei bit alti del PC. 
    -- Ogni ROM contiene 32 parole da 32 bit, quindi 128 byte. Oltre i 128 byte restituisce la sentinella 0 (per questo motivo il fetch_pc<128).
    -- La sentinella 0x00000000 ferma il fetch (non e una istruzione RISC-V valida).
    -- Il Fetch deve utilizzare il PC per leggere la parola macchina corretta dalla ROM. Il Fetch è un processo combinatorio, ma fetch_pc è un registro sincrono.
    process(all)
    begin
        raw_fetch_instr <= (others => '0'); -- Default sicuro fuori intervallo
        if fetch_pc < 128 and fetch_pc(1 downto 0) = "00" then
            -- Le 6 ROM selezionabili condividono lo stesso core; i bit (6 downto 2) indicizzano le 32 parole
            raw_fetch_instr <= PROGRAM_ROMS(program_select)(to_integer(fetch_pc(6 downto 2)));
            -- STRESS conserva lo stesso codice: si parametrizza solo ADDI x2,x0,N (PC=4).
            if program_select = PROG_STRESS and fetch_pc = 4 then
                raw_fetch_instr <= std_logic_vector(to_unsigned(STRESS_ITERATIONS, 12)) & x"00113";
            end if;
        end if;
    end process;

    fetch_valid <= '1' when (raw_fetch_instr /= x"00000000") else '0'; -- Ferma il fetch quando incontra la sentinella 0

    -- JAL reindirizza il fetch quando entra in IQ; il link PC+4 viene calcolato in ALU
    raw_opcode  <= raw_fetch_instr(6 downto 0);
    raw_imm_j   <= raw_fetch_instr(31) & raw_fetch_instr(19 downto 12) & raw_fetch_instr(20) & raw_fetch_instr(30 downto 21) & '0';
    fetch_imm_j <= std_logic_vector(resize(signed(raw_imm_j), 32)); -- Offset JAL esteso con segno a 32 bit

    -- Accoda una parola non nulla se IQ ha spazio e non e in corso un flush
    queue_push       <= fetch_valid and (not queue_full) and (not flush);
    queue_push_pc    <= std_logic_vector(fetch_pc);
    queue_push_instr <= raw_fetch_instr;

    
    -- Processo sincrono di aggiornamento del Fetch PC (predizione statica Not-Taken sui branch BEQ). Reset e Flush hanno la precedenza sul normale avanzamento sequenziale.
    -- Il PC può seguire 3 percorsi: PC=0, PC=target e PC=PC+4
    -- Il PC avanza solo quando queue_push=1. Se l'IQ è piena, il FETCH non avanza
    process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                fetch_pc <= (others => '0'); -- Riparte sempre dall'indirizzo 0x00 al reset
            elsif flush = '1' then
                -- Su misprediction di BEQ presa, scarta il percorso sequenziale e salta al target del ROB
                fetch_pc <= unsigned(flush_pc);
            elsif queue_push = '1' then
                if raw_opcode = OPCODE_J_TYPE then
                    -- Quando accoda JAL, il fetch prosegue dal target noto senza attendere il commit. Quindi la JAL viene implementata diversamente dalla BEQ.
                    fetch_pc <= unsigned(signed(fetch_pc) + signed(fetch_imm_j));
                else
                    -- Tutte le altre istruzioni (comprese le BEQ previste Not-Taken): prosegue sequenzialmente a PC+4
                    fetch_pc <= fetch_pc + 4;
                end if;
            end if;
        end if;
    end process;

    
    -- Istanza della Instruction Queue da 4 entry tra Fetch e Dispatcher
    u_queue : instruction_queue
        generic map (
            DEPTH => QUEUE_DEPTH
        )
        port map (
            clk         => clk,
            rst         => rst,
            flush       => flush,
            push        => queue_push,
            push_pc     => queue_push_pc,
            push_instr  => queue_push_instr,
            pop         => queue_pop,
            empty       => queue_empty,
            full        => queue_full,
            front_pc    => queue_front_pc,
            front_instr => queue_front_instr
        );

    -- Estrazione istruzione e PC dalla testa della coda IQ4 per la fase di Decode/Issue
    instr        <= queue_front_instr;
    dec_issue_pc <= unsigned(queue_front_pc);

    issue_pc     <= queue_front_pc; -- Propaga il PC reale al ROB (e ai trace)

    pc_out       <= queue_front_pc when queue_empty = '0' else std_logic_vector(fetch_pc); -- PC osservabile su porte debug

    -- Ora che l'istruzione è nell'IQ, il Dispatcher può leggerla e decodificarla.
    -- Scompattamento dei campi fissi dell'istruzione RISC-V a 32 bit.
    opcode   <= instr(6 downto 0);
    rd       <= instr(11 downto 7);
    funct3   <= instr(14 downto 12);
    rs1      <= instr(19 downto 15);
    rs2      <= instr(24 downto 20);
    funct7   <= instr(31 downto 25);

    -- Ricostruzione degli immediati secondo la codifica RISC-V (bit di segno sempre in posizione 31)
    -- Vengono distinti i vari immediati poichè nella codifica RISC-V gli immediati non occupano sempre gli stessi bit.
    raw_imm_i <= instr(31 downto 20);
    raw_imm_s <= instr(31 downto 25) & instr(11 downto 7);
    raw_imm_b <= instr(31) & instr(7) & instr(30 downto 25) & instr(11 downto 8) & '0';
    
    -- L'estensione del segno serve per rappresentare anche gli imeediati negativi
    imm_i     <= std_logic_vector(resize(signed(raw_imm_i), 32)); -- Estensione di segno I-type (ADDI, LW)
    imm_s     <= std_logic_vector(resize(signed(raw_imm_s), 32)); -- Estensione di segno S-type (SW)
    imm_b     <= std_logic_vector(resize(signed(raw_imm_b), 32)); -- Estensione di segno B-type (BEQ)

    -- Collegamenti diretti degli indirizzi sorgente verso RF, RAT e ROB (lettura combinatoria degli operandi)
    rf_rs1_addr  <= rs1;
    rf_rs2_addr  <= rs2;
    rat_rs1_addr <= rs1;
    rat_rs2_addr <= rs2;
    rs1_rob_tag  <= rat_rs1_tag; -- Il tag restituito dalla RAT viene usato subito per interrogare il ROB
    rs2_rob_tag  <= rat_rs2_tag;

    -- Decoder del sottoinsieme implementato; un'istruzione non supportata blocca la testa IQ.
    process(opcode, funct3, funct7)
    begin
        valid_instr <= '0';
        is_mul_op   <= '0';
        is_lsu_op   <= '0';
        is_store_op <= '0';
        is_branch   <= '0';
        is_jal      <= '0';
        use_imm     <= '0';
        decoded_op  <= ALU_ADD; 

        -- ADD, SUB, MUL condividono lo stesso opcode e stessa funct3, ma si distinguono tramite funct7.
        -- Usiamo decode_op perchè vogliamo convertire la codifica ISA in una codifica interna più semplice per la ALU.
        if opcode = OPCODE_R_TYPE and funct3 = "000" then
            valid_instr <= '1';
            if funct7 = FUNCT7_M_EXT then
                decoded_op <= ALU_MUL; -- MUL -> instradata a mul_rs
                is_mul_op  <= '1';
            elsif funct7 = FUNCT7_SUB then
                decoded_op <= ALU_SUB; -- SUB -> instradata ad alu_rs
            elsif funct7 = FUNCT7_ADD then
                decoded_op <= ALU_ADD; -- ADD -> instradata ad alu_rs
            else
                valid_instr <= '0'; -- R-type non supportata: resta in IQ e non viene emessa; è il valore di default del decoder.
            end if;

        elsif opcode = OPCODE_I_TYPE and funct3 = "000" then
            valid_instr <= '1';
            use_imm     <= '1';     -- ADDI usa imm_i come secondo operando
            decoded_op  <= ALU_ADD;

        elsif opcode = OPCODE_LOAD and funct3 = "010" then
            valid_instr <= '1';
            is_lsu_op   <= '1';     -- LW -> instradata a lsu_rs
            decoded_op  <= ALU_LW;

        elsif opcode = OPCODE_STORE and funct3 = "010" then
            valid_instr <= '1';
            is_lsu_op   <= '1';     -- SW -> instradata a lsu_rs (scrivera RAM solo al commit)
            is_store_op <= '1';
            decoded_op  <= ALU_SW;

        elsif opcode = OPCODE_B_TYPE and funct3 = "000" then
            valid_instr <= '1';
            is_branch   <= '1';     -- BEQ -> confronta operandi nella ALU; eventuale flush al commit ROB
            decoded_op  <= ALU_BEQ;

        elsif opcode = OPCODE_J_TYPE then
            valid_instr <= '1';
            is_jal      <= '1';     -- JAL usa la ALU per calcolare PC+4 da salvare nel registro link rd
            decoded_op  <= ALU_ADD;
        end if;
    end process;

    -- Issue: la RAT seleziona RF oppure produttore pendente; bypass ROB/CDB o attesa del tag
    process(queue_empty, valid_instr, flush, is_mul_op, is_lsu_op, is_store_op, is_branch, is_jal,
            alu_rs_full, mul_rs_full, lsu_rs_full, rob_full,
            decoded_op, rd, alloc_rob_tag, dec_issue_pc, imm_b, imm_i, imm_s,
            rat_rs1_busy, rat_rs1_tag, rf_rs1_data, rs1_rob_ready, rs1_rob_value,
            rat_rs2_busy, rat_rs2_tag, rf_rs2_data, rs2_rob_ready, rs2_rob_value,
            use_imm, cdb_valid, cdb_tag, cdb_value)
    begin
        -- Default: nessuna emissione finche tutte le risorse necessarie non sono libere
        issue_alu_we    <= '0';
        issue_mul_we    <= '0';
        issue_lsu_we    <= '0';
        issue_rob_we    <= '0';
        can_issue       <= '0';

        issue_tag       <= alloc_rob_tag; -- Assegna sempre il prossimo tag libero indicato dal ROB (tail_ptr). Quindi il ROB controlla l'allocazione dei TAG.
        issue_op        <= decoded_op;
        issue_is_branch <= is_branch;
        issue_is_store  <= is_store_op;

        -- Calcola l'indirizzo di salto della BEQ gia all'Issue e lo salva nel campo target del ROB
        issue_target    <= std_logic_vector(unsigned(signed(dec_issue_pc) + signed(imm_b)));

        -- SW e BEQ non scrivono alcun registro architetturale, quindi forzano issue_rd = x0 (naturalmente il Commit avviene, ma non scrive nulla nel RF)
        if is_store_op = '1' then
            issue_imm <= imm_s;
            issue_rd  <= (others => '0');
        elsif is_branch = '1' then
            issue_imm <= (others => '0');
            issue_rd  <= (others => '0');
        else
            issue_imm <= imm_i;
            issue_rd  <= rd;
        end if;

        -- Controllo risorse strutturali: serve la IQ non vuota, nessun flush, posto nel ROB E posto nella RS giusta
        -- Quindi possiamo emettere un'istruzione se queue_empty=0, valid_istr=1, flush=0, rob_full=0 e la RS target non è piena. 
        -- Quando queste condizioni sono vere => can_issue=1 => Il Dispatcher abilita il ROB e la RS appropriata => queue_pop = can_issue = 1.
        -- Se can_issue=0 => Il Dispatcher non emette l'istruzione e resta in testa alla IQ finchè non si liberano le risorse necessarie.
        if queue_empty = '0' and valid_instr = '1' and flush = '0' and rob_full = '0' then
            if is_mul_op = '1' and mul_rs_full = '0' then
                issue_mul_we <= '1';
                issue_rob_we <= '1';
                can_issue    <= '1';
            elsif is_lsu_op = '1' and lsu_rs_full = '0' then
                issue_lsu_we <= '1';
                issue_rob_we <= '1';
                can_issue    <= '1';
            elsif is_mul_op = '0' and is_lsu_op = '0' and alu_rs_full = '0' then
                issue_alu_we <= '1';
                issue_rob_we <= '1';
                can_issue    <= '1';
            end if;
        end if;

        -- Ricerca operando 1: JAL usa PC; altrimenti cerca in ordine RF -> ROB -> CDB -> attendi tag in RS
        if is_jal = '1' then
            issue_vj      <= std_logic_vector(dec_issue_pc); -- JAL somma PC + 4 nella ALU
            issue_qj_busy <= '0';
            issue_qj_tag  <= (others => '0');
        
        -- Quindi per ogni registro sorgente, il modulo deve capire se può usare il valore nel RF oppure se esiste una versione più recente nel ROB.
       
        elsif rat_rs1_busy = '0' then -- 1) Nessuna scrittura pendente nella RAT: valore definitivo disponibile nel Register File
            issue_vj      <= rf_rs1_data;
            issue_qj_busy <= '0';
            issue_qj_tag  <= (others => '0');
        
        elsif rs1_rob_ready = '1' then -- 2) Produttore ancora nel ROB (non ancora al commit) ma risultato gia calcolato
            issue_vj      <= rs1_rob_value;
            issue_qj_busy <= '0';
            issue_qj_tag  <= (others => '0');
        
        elsif cdb_valid = '1' and cdb_tag = rat_rs1_tag then -- 3) Produttore sta trasmettendo sul CDB proprio in questo ciclo: bypass diretto al volo
            issue_vj      <= cdb_value;
            issue_qj_busy <= '0';
            issue_qj_tag  <= (others => '0');
        
        else -- 4) Dato non ancora prodotto: invia alla RS il tag ROB da aspettare snooping il CDB
            issue_vj      <= (others => '0');
            issue_qj_busy <= '1';
            issue_qj_tag  <= rat_rs1_tag;
        end if;

        -- Ricerca operando 2: 4 per JAL, immediato per ADDI, altrimenti RF -> ROB -> CDB -> attendi tag in RS
        if is_jal = '1' then
            issue_vk      <= std_logic_vector(to_unsigned(4, 32)); -- Costante 4 per PC+4 del link JAL
            issue_qk_busy <= '0';
            issue_qk_tag  <= (others => '0');
        elsif use_imm = '1' then
            -- ADDI: il secondo operando e l'immediato esteso a segno, sempre pronto
            issue_vk      <= imm_i;
            issue_qk_busy <= '0';
            issue_qk_tag  <= (others => '0');
        elsif rat_rs2_busy = '0' then
            -- 1) Nessun produttore in volo nella RAT: legge direttamente dal RF
            issue_vk      <= rf_rs2_data;
            issue_qk_busy <= '0';
            issue_qk_tag  <= (others => '0');
        elsif rs2_rob_ready = '1' then
            -- 2) Valore gia pronto nel ROB in attesa di commit
            issue_vk      <= rs2_rob_value;
            issue_qk_busy <= '0';
            issue_qk_tag  <= (others => '0');
        elsif cdb_valid = '1' and cdb_tag = rat_rs2_tag then
            -- 3) Valore in transito sul CDB proprio in questo ciclo (evita di restare bloccati con tag gia perso!)
            issue_vk      <= cdb_value;
            issue_qk_busy <= '0';
            issue_qk_tag  <= (others => '0');
        else
            -- 4) Valore futuro: la RS aspettera rat_rs2_tag sul CDB
            issue_vk      <= (others => '0');
            issue_qk_busy <= '1';
            issue_qk_tag  <= rat_rs2_tag;
        end if;
    end process;

    queue_pop <= can_issue; -- Estrae l'istruzione dalla coda IQ4 solo nel ciclo in cui va effettivamente in Issue

end architecture rtl;
