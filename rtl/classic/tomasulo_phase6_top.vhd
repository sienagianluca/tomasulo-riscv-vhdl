-- Top-level del core Tomasulo classico: interconnette dispatcher/IQ, RAT, RF, ROB, le 3 RS (ALU/MUL/LSU), unita, RAM e arbitro CDB.
-- Questo file NON contiene direttamente l'algoritmo di schedluling Tomasulo, ma solo la connessione dei moduli che lo implementano.

--Il Dispatcher invia le isttuzioni al ROB e alle RS. Le FU completano indipendemente e pubblicano i risultati sul CDB, che li distribuisce a tutte le RS e al ROB.
--Il ROB mantiene l'ordine di programma (commit In-Order), aggiornando il Register File architetturale e la RAM dati. Inoltre genera il FLUSH in caso di misprecition.

library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;
use work.tomasulo_pkg.all;

entity tomasulo_phase6_top is
    -- Parametri generici per selezionare il benchmark e il numero di iterazioni del loop stress (servono per la configurazione del modulo)
    generic (
        PROG_SEL : prog_sel_t := PROG_DOT_PRODUCT; -- Seleziona il benchmark per i testbench standalone (in questo caso il default e' il dot product)
        STRESS_ITERATIONS : positive range 1 to 2047 := 12 -- Solo il limite del loop stress. Permette di cambiare il numero di iterazioni senza ricompilare il core
    );
    
    -- Porte di interfaccia con cui il modulo comunica con l'esterno
    port (
        clk                  : in  std_logic;                          -- Clock di core
        rst                  : in  std_logic;                          -- Reset sincrono globale

        -- Uscite di debug e telemetria collegate ai testbench e alle sonde ILA su ZedBoard
        dbg_pc               : out std_logic_vector(31 downto 0);      -- PC in testa alla IQ (o Fetch PC)
        dbg_cdb_valid        : out std_logic;                          -- Broadcast CDB attivo
        dbg_cdb_tag          : out std_logic_vector(TAG_BITS-1 downto 0); -- Tag ROB pubblicato sul CDB
        dbg_cdb_value        : out std_logic_vector(31 downto 0);      -- Valore pubblicato sul CDB
        dbg_cdb_dest         : out std_logic_vector(4 downto 0);       -- Registro destinazione dell'evento CDB
        dbg_alu_cdb_stall    : out std_logic;                          -- Stallo ALU contro MUL/LSU sul CDB
        dbg_lsu_cdb_stall    : out std_logic;                          -- Stallo LSU contro MUL sul CDB

        dbg_commit_ack       : out std_logic;                          -- '1' nel ciclo in cui la testa del ROB ritira
        dbg_commit_pc        : out std_logic_vector(31 downto 0);      -- PC dell'istruzione ritirata
        dbg_commit_we        : out std_logic;                          -- Scrittura sul Register File
        dbg_commit_tag       : out std_logic_vector(TAG_BITS-1 downto 0); -- Tag ROB ritirato (= head_ptr)
        dbg_commit_rd        : out std_logic_vector(4 downto 0);       -- Registro scritto al commit
        dbg_commit_value     : out std_logic_vector(31 downto 0);      -- Valore scritto nel RF (o nella RAM per SW)
        dbg_commit_is_branch : out std_logic;                          -- '1' al commit di una BEQ

        dbg_mem_we           : out std_logic;                          -- Scrittura in RAM al commit di una SW
        dbg_mem_addr         : out std_logic_vector(31 downto 0);      -- Indirizzo byte della SW, valido con dbg_mem_we=1
        dbg_mem_wdata        : out std_logic_vector(31 downto 0);      -- Dato della SW, valido con dbg_mem_we=1

        dbg_flush            : out std_logic;                          -- '1' quando una BEQ presa provoca flush
        dbg_flush_pc         : out std_logic_vector(31 downto 0);      -- Indirizzo di ripartenza dopo il flush

        dbg_issue_we         : out std_logic;                          -- '1' nel ciclo di allocazione di una nuova istruzione
        dbg_issue_pc         : out std_logic_vector(31 downto 0);      -- PC dell'istruzione emessa
        dbg_issue_tag        : out std_logic_vector(TAG_BITS-1 downto 0); -- Tag ROB assegnato all'issue
        dbg_dump             : in  std_logic := '0';                   -- Solo simulazione: trigger stampa RF e RAM
        -- Se non collegata, conserva il programma del generic dei vecchi TB.
        -- Sulla ZedBoard permette di cambiare programma a runtime (assieme al reset del core).
        program_select       : in prog_sel_t := PROG_SEL
    );
end entity tomasulo_phase6_top;


-- Ora definiamo i segnali interni che collegano i moduli interni tra loro. Tutti i segnali sono locali all'architettura e non escono dal core.
architecture rtl of tomasulo_phase6_top is

    -- Segnali di flush dal ROB verso dispatcher, RAT, IQ, RS e unita
    signal flush           : std_logic;
    signal flush_pc        : std_logic_vector(31 downto 0);

    -- Segnali di controllo spazio e allocazione tag tra RS, ROB e dispatcher
    signal alu_rs_full     : std_logic;
    signal mul_rs_full     : std_logic;
    signal lsu_rs_full     : std_logic;
    signal rob_full        : std_logic;
    signal alloc_rob_tag   : std_logic_vector(TAG_BITS-1 downto 0);

    -- Bus lettura bypass di operandi gia pronti nel ROB
    signal rs1_rob_tag     : std_logic_vector(TAG_BITS-1 downto 0);
    signal rs1_rob_ready   : std_logic;
    signal rs1_rob_value   : std_logic_vector(31 downto 0);
    signal rs2_rob_tag     : std_logic_vector(TAG_BITS-1 downto 0);
    signal rs2_rob_ready   : std_logic;
    signal rs2_rob_value   : std_logic_vector(31 downto 0);

    -- Bus lettura Register File architetturale
    signal rf_rs1_addr     : std_logic_vector(4 downto 0);
    signal rf_rs1_data     : std_logic_vector(31 downto 0);
    signal rf_rs2_addr     : std_logic_vector(4 downto 0);
    signal rf_rs2_data     : std_logic_vector(31 downto 0);

    -- Bus interrogazione RAT (Register Alias Table)
    signal rat_rs1_addr    : std_logic_vector(4 downto 0);
    signal rat_rs1_busy    : std_logic;
    signal rat_rs1_tag     : std_logic_vector(TAG_BITS-1 downto 0);
    signal rat_rs2_addr    : std_logic_vector(4 downto 0);
    signal rat_rs2_busy    : std_logic;
    signal rat_rs2_tag     : std_logic_vector(TAG_BITS-1 downto 0);

    -- Bus Issue dal dispatcher verso ROB, RAT e RS. Sono i segnali di abilitazione per l'allocazione di una nuova istruzione
    signal issue_alu_we    : std_logic;
    signal issue_mul_we    : std_logic;
    signal issue_lsu_we    : std_logic;
    signal issue_rob_we    : std_logic; --Ogni istruzione allocata deve essere registrata nel ROB, anche se non produce un risultato
    signal issue_pc        : std_logic_vector(31 downto 0);
    signal issue_op        : alu_op_t;
    signal issue_rd        : std_logic_vector(4 downto 0);
    signal issue_tag       : std_logic_vector(TAG_BITS-1 downto 0);
    signal issue_is_branch : std_logic;
    signal issue_is_store  : std_logic;
    signal issue_target    : std_logic_vector(31 downto 0);
    signal issue_imm       : std_logic_vector(31 downto 0);
    signal issue_vj        : std_logic_vector(31 downto 0);
    signal issue_vk        : std_logic_vector(31 downto 0);
    signal issue_qj_busy   : std_logic;
    signal issue_qj_tag    : std_logic_vector(TAG_BITS-1 downto 0);
    signal issue_qk_busy   : std_logic;
    signal issue_qk_tag    : std_logic_vector(TAG_BITS-1 downto 0);

    -- Collegamenti tra le Reservation Stations e le rispettive unita di calcolo
    signal alu_exec_valid  : std_logic;
    signal alu_exec_op     : alu_op_t;
    signal alu_exec_vj     : std_logic_vector(31 downto 0);
    signal alu_exec_vk     : std_logic_vector(31 downto 0);
    signal alu_exec_tag    : std_logic_vector(TAG_BITS-1 downto 0);
    signal alu_exec_dest   : std_logic_vector(4 downto 0);

    signal mul_exec_valid  : std_logic;
    signal mul_exec_vj     : std_logic_vector(31 downto 0);
    signal mul_exec_vk     : std_logic_vector(31 downto 0);
    signal mul_exec_tag    : std_logic_vector(TAG_BITS-1 downto 0);
    signal mul_exec_dest   : std_logic_vector(4 downto 0);

    -- Risultati dalle unita funzionali verso l'arbitro CDB + segnali di backpressure
    signal alu_done        : std_logic;
    signal alu_tag         : std_logic_vector(TAG_BITS-1 downto 0);
    signal alu_value       : std_logic_vector(31 downto 0);
    signal alu_dest        : std_logic_vector(4 downto 0);

    signal mul_done        : std_logic;
    signal mul_tag         : std_logic_vector(TAG_BITS-1 downto 0);
    signal mul_value       : std_logic_vector(31 downto 0);
    signal mul_dest        : std_logic_vector(4 downto 0);

    signal lsu_done        : std_logic;
    signal lsu_tag         : std_logic_vector(TAG_BITS-1 downto 0);
    signal lsu_value       : std_logic_vector(31 downto 0);
    signal lsu_addr        : std_logic_vector(31 downto 0);
    signal lsu_dest        : std_logic_vector(4 downto 0);

    signal alu_cdb_stall   : std_logic;
    signal lsu_cdb_stall   : std_logic;

    -- Common Data Bus condiviso. Quando una FU produce un risultato, lo pubblica sul CDB e tutte le RS e il ROB lo leggono in combinazione (quindi non ci sono stalli in lettura)
    -- Svantaggio: Può essere pubblicato un solo risultato per ciclo, quindi possono verificarsi contese tra le FU (è un collo di bottiglia del core Tomasulo classico)
    signal cdb_valid       : std_logic;
    signal cdb_tag         : std_logic_vector(TAG_BITS-1 downto 0);
    signal cdb_value       : std_logic_vector(31 downto 0);
    signal cdb_addr        : std_logic_vector(31 downto 0);
    signal cdb_dest        : std_logic_vector(4 downto 0);

    -- Interfaccia di controllo sicurezza load tra LSU e ROB
    signal lsu_check_tag   : std_logic_vector(TAG_BITS-1 downto 0);
    signal lsu_check_addr  : std_logic_vector(31 downto 0);
    signal lsu_load_safe   : std_logic;

    -- Interfaccia memoria dati (lettura combinatoria da LSU, scrittura sincrona dal commit ROB)
    signal mem_raddr       : std_logic_vector(31 downto 0);
    signal mem_rdata       : std_logic_vector(31 downto 0);
    signal commit_mem_we   : std_logic;
    signal commit_mem_addr : std_logic_vector(31 downto 0);
    signal commit_mem_wdata: std_logic_vector(31 downto 0);

    -- Segnali di commit in ordine dal ROB verso RF, RAT, LSU e debug
    signal commit_ack       : std_logic;
    signal commit_pc        : std_logic_vector(31 downto 0);
    signal commit_we        : std_logic;
    signal commit_rd        : std_logic_vector(4 downto 0);
    signal commit_value     : std_logic_vector(31 downto 0);
    signal commit_tag       : std_logic_vector(TAG_BITS-1 downto 0);
    signal commit_is_branch : std_logic;


--Ora creiamo le istanze dei moduli interni e colleghiamoli tra loro con i segnali definiti sopra
begin

    -- 1) Front-end: Fetch dalla ROM, coda IQ4, Decode e Issue verso ROB/RAT/RS
    u_dispatcher : entity work.inst_mem_dispatcher
        generic map (
            PROG_SEL => PROG_SEL,
            STRESS_ITERATIONS => STRESS_ITERATIONS
        )
        port map (
            clk             => clk,
            rst             => rst,
            program_select  => program_select,
            flush           => flush,
            flush_pc        => flush_pc,
            alu_rs_full     => alu_rs_full,
            mul_rs_full     => mul_rs_full,
            lsu_rs_full     => lsu_rs_full,
            rob_full        => rob_full,
            alloc_rob_tag   => alloc_rob_tag,
            rs1_rob_tag     => rs1_rob_tag,
            rs1_rob_ready   => rs1_rob_ready,
            rs1_rob_value   => rs1_rob_value,
            rs2_rob_tag     => rs2_rob_tag,
            rs2_rob_ready   => rs2_rob_ready,
            rs2_rob_value   => rs2_rob_value,
            rf_rs1_addr     => rf_rs1_addr,
            rf_rs1_data     => rf_rs1_data,
            rf_rs2_addr     => rf_rs2_addr,
            rf_rs2_data     => rf_rs2_data,
            rat_rs1_addr    => rat_rs1_addr,
            rat_rs1_busy    => rat_rs1_busy,
            rat_rs1_tag     => rat_rs1_tag,
            rat_rs2_addr    => rat_rs2_addr,
            rat_rs2_busy    => rat_rs2_busy,
            rat_rs2_tag     => rat_rs2_tag,
            cdb_valid       => cdb_valid,
            cdb_tag         => cdb_tag,
            cdb_value       => cdb_value,
            issue_alu_we    => issue_alu_we,
            issue_mul_we    => issue_mul_we,
            issue_lsu_we    => issue_lsu_we,
            issue_rob_we    => issue_rob_we,
            issue_pc        => issue_pc,
            issue_op        => issue_op,
            issue_rd        => issue_rd,
            issue_tag       => issue_tag,
            issue_is_branch => issue_is_branch,
            issue_is_store  => issue_is_store,
            issue_target    => issue_target,
            issue_imm       => issue_imm,
            issue_vj        => issue_vj,
            issue_vk        => issue_vk,
            issue_qj_busy   => issue_qj_busy,
            issue_qj_tag    => issue_qj_tag,
            issue_qk_busy   => issue_qk_busy,
            issue_qk_tag    => issue_qk_tag,
            pc_out          => dbg_pc
        );

    -- 2) Reorder Buffer: mantiene l'ordine di programma dalla allocazione al commit preciso e genera il flush
    u_rob : entity work.rob
        port map (
            clk              => clk,
            rst              => rst,
            rob_full         => rob_full,
            alloc_rob_tag    => alloc_rob_tag,
            issue_we         => issue_rob_we,
            issue_pc         => issue_pc,
            issue_rd         => issue_rd,
            issue_is_branch  => issue_is_branch,
            issue_is_store   => issue_is_store,
            issue_target     => issue_target,
            rs1_rob_tag      => rs1_rob_tag,
            rs1_rob_ready    => rs1_rob_ready,
            rs1_rob_value    => rs1_rob_value,
            rs2_rob_tag      => rs2_rob_tag,
            rs2_rob_ready    => rs2_rob_ready,
            rs2_rob_value    => rs2_rob_value,
            cdb_valid        => cdb_valid,
            cdb_tag          => cdb_tag,
            cdb_value        => cdb_value,
            cdb_addr         => cdb_addr,
            lsu_check_tag    => lsu_check_tag,
            lsu_check_addr   => lsu_check_addr,
            lsu_load_safe    => lsu_load_safe,
            commit_ack       => commit_ack,
            commit_we        => commit_we,
            commit_pc        => commit_pc,
            commit_rd        => commit_rd,
            commit_value     => commit_value,
            commit_tag       => commit_tag,
            commit_is_branch => commit_is_branch,
            commit_mem_we    => commit_mem_we,
            commit_mem_addr  => commit_mem_addr,
            commit_mem_wdata => commit_mem_wdata,
            flush_out        => flush,
            flush_pc_out     => flush_pc
        );

    -- 3) Register File architetturale (scritto solo al commit con protezione x0=0)
    u_rf : entity work.register_file
        port map (
            clk          => clk,
            rst          => rst,
            rs1_addr     => rf_rs1_addr,
            rs1_data     => rf_rs1_data,
            rs2_addr     => rf_rs2_addr,
            rs2_data     => rf_rs2_data,
            commit_we    => commit_we,
            commit_rd    => commit_rd,
            commit_value => commit_value,
            dbg_dump     => dbg_dump
        );

    -- 4) Register Alias Table (rinomina registri all'Issue, libera solo a tag coincidente al Commit)
    u_rat : entity work.rat
        port map (
            clk        => clk,
            rst        => rst,
            flush      => flush,
            rs1_addr   => rat_rs1_addr,
            rs1_busy   => rat_rs1_busy,
            rs1_tag    => rat_rs1_tag,
            rs2_addr   => rat_rs2_addr,
            rs2_busy   => rat_rs2_busy,
            rs2_tag    => rat_rs2_tag,
            issue_we   => issue_rob_we,
            issue_rd   => issue_rd,
            issue_tag  => issue_tag,
            commit_we  => commit_we,
            commit_rd  => commit_rd,
            commit_tag => commit_tag
        );

    -- 5) Canale ALU: 4 Reservation Stations + unita ALU a 1 ciclo congelabile
    u_alu_rs : entity work.alu_rs
        port map (
            clk           => clk,
            rst           => rst,
            flush         => flush,
            rs_full       => alu_rs_full,
            issue_we      => issue_alu_we,
            issue_op      => issue_op,
            issue_rd      => issue_rd,
            issue_tag     => issue_tag,
            issue_vj      => issue_vj,
            issue_vk      => issue_vk,
            issue_qj_busy => issue_qj_busy,
            issue_qj_tag  => issue_qj_tag,
            issue_qk_busy => issue_qk_busy,
            issue_qk_tag  => issue_qk_tag,
            cdb_valid     => cdb_valid,
            cdb_tag       => cdb_tag,
            cdb_value     => cdb_value,
            alu_stall     => alu_cdb_stall,
            exec_valid    => alu_exec_valid,
            exec_op       => alu_exec_op,
            exec_vj       => alu_exec_vj,
            exec_vk       => alu_exec_vk,
            exec_tag      => alu_exec_tag,
            exec_dest     => alu_exec_dest
        );

    u_alu : entity work.alu
        port map (
            clk        => clk,
            rst        => rst,
            flush      => flush,
            exec_valid => alu_exec_valid,
            exec_op    => alu_exec_op,
            exec_vj    => alu_exec_vj,
            exec_vk    => alu_exec_vk,
            exec_tag   => alu_exec_tag,
            exec_dest  => alu_exec_dest,
            cdb_stall  => alu_cdb_stall,
            alu_done   => alu_done,
            alu_tag    => alu_tag,
            alu_value  => alu_value,
            alu_dest   => alu_dest
        );

    -- 6) Canale MUL: 2 Reservation Stations + pipeline MUL a 3 cicli (priorita massima sul CDB)
    u_mul_rs : entity work.mul_rs
        port map (
            clk           => clk,
            rst           => rst,
            flush         => flush,
            mul_rs_full   => mul_rs_full,
            issue_we      => issue_mul_we,
            issue_rd      => issue_rd,
            issue_tag     => issue_tag,
            issue_vj      => issue_vj,
            issue_vk      => issue_vk,
            issue_qj_busy => issue_qj_busy,
            issue_qj_tag  => issue_qj_tag,
            issue_qk_busy => issue_qk_busy,
            issue_qk_tag  => issue_qk_tag,
            cdb_valid     => cdb_valid,
            cdb_tag       => cdb_tag,
            cdb_value     => cdb_value,
            exec_valid    => mul_exec_valid,
            exec_vj       => mul_exec_vj,
            exec_vk       => mul_exec_vk,
            exec_tag      => mul_exec_tag,
            exec_dest     => mul_exec_dest
        );

    u_mul_unit : entity work.mul_unit
        port map (
            clk        => clk,
            rst        => rst,
            flush      => flush,
            exec_valid => mul_exec_valid,
            exec_vj    => mul_exec_vj,
            exec_vk    => mul_exec_vk,
            exec_tag   => mul_exec_tag,
            exec_dest  => mul_exec_dest,
            mul_done   => mul_done,
            mul_tag    => mul_tag,
            mul_value  => mul_value,
            mul_dest   => mul_dest
        );

    -- 7) Canale Memoria: 4 stazioni LSU con controllo disambiguazione sul ROB + Data RAM 32 word
    u_lsu_rs : entity work.lsu_rs
        port map (
            clk            => clk,
            rst            => rst,
            flush          => flush,
            lsu_rs_full    => lsu_rs_full,
            issue_we       => issue_lsu_we,
            issue_op       => issue_op,
            issue_rd       => issue_rd,
            issue_tag      => issue_tag,
            issue_vj       => issue_vj,
            issue_vk       => issue_vk,
            issue_qj_busy  => issue_qj_busy,
            issue_qj_tag   => issue_qj_tag,
            issue_qk_busy  => issue_qk_busy,
            issue_qk_tag   => issue_qk_tag,
            issue_imm      => issue_imm,
            cdb_valid      => cdb_valid,
            cdb_tag        => cdb_tag,
            cdb_value      => cdb_value,
            lsu_check_tag  => lsu_check_tag,
            lsu_check_addr => lsu_check_addr,
            lsu_load_safe  => lsu_load_safe,
            rob_head_tag   => commit_tag, -- Passa il puntatore di testa ROB per ordinare per eta le load
            mem_raddr      => mem_raddr,
            mem_rdata      => mem_rdata,
            lsu_cdb_stall  => lsu_cdb_stall,
            lsu_done       => lsu_done,
            lsu_tag        => lsu_tag,
            lsu_value      => lsu_value,
            lsu_addr       => lsu_addr,
            lsu_dest       => lsu_dest
        );

    u_data_mem : entity work.data_mem
        port map (
            clk              => clk,
            rst              => rst,
            mem_raddr        => mem_raddr,
            mem_rdata        => mem_rdata,
            commit_mem_we    => commit_mem_we,
            commit_mem_addr  => commit_mem_addr,
            commit_mem_wdata => commit_mem_wdata,
            dbg_dump         => dbg_dump
        );

    -- 8) Arbitro CDB combinatorio: risolve contese con priorita fissa MUL > LSU > ALU
    u_cdb_arbiter : entity work.cdb_arbiter
        port map (
            alu_done      => alu_done,
            alu_tag       => alu_tag,
            alu_value     => alu_value,
            alu_dest      => alu_dest,
            mul_done      => mul_done,
            mul_tag       => mul_tag,
            mul_value     => mul_value,
            mul_dest      => mul_dest,
            lsu_done      => lsu_done,
            lsu_tag       => lsu_tag,
            lsu_value     => lsu_value,
            lsu_addr      => lsu_addr,
            lsu_dest      => lsu_dest,
            lsu_cdb_stall => lsu_cdb_stall,
            alu_cdb_stall => alu_cdb_stall,
            cdb_valid     => cdb_valid,
            cdb_tag       => cdb_tag,
            cdb_value     => cdb_value,
            cdb_addr      => cdb_addr,
            cdb_dest      => cdb_dest
        );

    
    -- Collegamento dei segnali interni verso le porte esterne di osservazione/debug
    dbg_cdb_valid        <= cdb_valid;
    dbg_cdb_tag          <= cdb_tag;
    dbg_cdb_value        <= cdb_value;
    dbg_cdb_dest         <= cdb_dest;
    dbg_alu_cdb_stall    <= alu_cdb_stall;
    dbg_lsu_cdb_stall    <= lsu_cdb_stall;

    dbg_commit_ack       <= commit_ack;
    dbg_commit_pc        <= commit_pc;
    dbg_commit_we        <= commit_we;
    dbg_commit_tag       <= commit_tag;
    dbg_commit_rd        <= commit_rd;
    dbg_commit_value     <= commit_value;
    dbg_commit_is_branch <= commit_is_branch;

    dbg_mem_we           <= commit_mem_we;
    dbg_mem_addr         <= commit_mem_addr;
    dbg_mem_wdata        <= commit_mem_wdata;

    dbg_flush            <= flush;
    dbg_flush_pc         <= flush_pc;

    dbg_issue_we         <= issue_rob_we;
    dbg_issue_pc         <= issue_pc;
    dbg_issue_tag        <= issue_tag;
end architecture rtl;
