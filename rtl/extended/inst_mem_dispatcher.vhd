-- Fetch con predittore dinamico a 2 bit (BHT) + Instruction Queue + Decode/Dispatcher (versione estesa).
-- Se la BHT predice Taken, il Fetch salta subito al target; la predizione viene salvata nel ROB e verificata al commit.
-- Progetto originale di Riccardo Danei; revisione correttiva commentata.

library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;
use work.tomasulo_pkg.all;
use work.programs_pkg.all;

entity inst_mem_dispatcher is
    generic (
        PROG_SEL : prog_sel_t := PROG_DOT_PRODUCT; -- Benchmark di default
        STRESS_ITERATIONS : positive range 1 to 2047 := 12; -- Solo il limite del loop stress
        BHT_ENABLED : boolean := ENABLE_PREDICTOR -- Override per confrontare BHT e not-taken sullo stesso core
    );
    port (
        clk              : in  std_logic;                          -- Clock di sistema
        rst              : in  std_logic;                          -- Reset sincrono
        flush            : in  std_logic;                          -- Flush dal ROB per misprediction (sia Taken sia Not-Taken)
        flush_pc         : in  std_logic_vector(31 downto 0);      -- Nuovo PC corretto (target se preso, PC+4 se non preso)

        -- Backpressure da RS e ROB
        alu_rs_full      : in  std_logic;
        mul_rs_full      : in  std_logic;
        lsu_rs_full      : in  std_logic;
        rob_full         : in  std_logic;
        alloc_rob_tag    : in  std_logic_vector(TAG_BITS-1 downto 0);

        -- Bypass operandi pronti nel ROB
        rs1_rob_tag      : out std_logic_vector(TAG_BITS-1 downto 0);
        rs1_rob_ready    : in  std_logic;
        rs1_rob_value    : in  std_logic_vector(31 downto 0);
        rs2_rob_tag      : out std_logic_vector(TAG_BITS-1 downto 0);
        rs2_rob_ready    : in  std_logic;
        rs2_rob_value    : in  std_logic_vector(31 downto 0);

        -- Register File architetturale
        rf_rs1_addr      : out std_logic_vector(4 downto 0);
        rf_rs1_data      : in  std_logic_vector(31 downto 0);
        rf_rs2_addr      : out std_logic_vector(4 downto 0);
        rf_rs2_data      : in  std_logic_vector(31 downto 0);

        -- RAT (Register Alias Table)
        rat_rs1_addr     : out std_logic_vector(4 downto 0);
        rat_rs1_busy     : in  std_logic;
        rat_rs1_tag      : in  std_logic_vector(TAG_BITS-1 downto 0);
        rat_rs2_addr     : out std_logic_vector(4 downto 0);
        rat_rs2_busy     : in  std_logic;
        rat_rs2_tag      : in  std_logic_vector(TAG_BITS-1 downto 0);

        -- Snoop CDB all'Issue
        cdb_valid        : in  std_logic;
        cdb_tag          : in  std_logic_vector(TAG_BITS-1 downto 0);
        cdb_value        : in  std_logic_vector(31 downto 0);

        -- Write enables di Issue verso una RS + ROB/RAT
        issue_alu_we     : out std_logic;
        issue_mul_we     : out std_logic;
        issue_lsu_we     : out std_logic;
        issue_rob_we     : out std_logic;

        -- Metadati, predizione e operandi verso ROB e RS
        issue_pc         : out std_logic_vector(31 downto 0);
        issue_op         : out alu_op_t;
        issue_rd         : out std_logic_vector(4 downto 0);
        issue_tag        : out std_logic_vector(TAG_BITS-1 downto 0);
        issue_is_branch  : out std_logic;
        issue_is_store   : out std_logic;
        issue_pred_taken : out std_logic;                      -- Predizione usata in fetch, salvata nel ROB per il confronto al commit
        predictor_update : in std_logic;                       -- Impulso dal ROB al commit di una BEQ (aggiorna BHT)
        predictor_pc     : in std_logic_vector(31 downto 0);   -- PC della BEQ committata
        predictor_taken  : in std_logic;                       -- Esito effettivo (commit_value(0)) per addestrare la BHT
        issue_target     : out std_logic_vector(31 downto 0);
        issue_imm        : out std_logic_vector(31 downto 0);
        issue_vj         : out std_logic_vector(31 downto 0);
        issue_vk         : out std_logic_vector(31 downto 0);
        issue_qj_busy    : out std_logic;
        issue_qj_tag     : out std_logic_vector(TAG_BITS-1 downto 0);
        issue_qk_busy    : out std_logic;
        issue_qk_tag     : out std_logic_vector(TAG_BITS-1 downto 0);

        pc_out           : out std_logic_vector(31 downto 0);
        program_select   : in prog_sel_t := PROG_SEL
    );
end entity inst_mem_dispatcher;

architecture rtl of inst_mem_dispatcher is

    -- Segnali di Fetch e pre-decodifica JAL
    signal fetch_pc         : unsigned(31 downto 0) := (others => '0');
    signal raw_fetch_instr  : std_logic_vector(31 downto 0);
    signal fetch_valid      : std_logic;
    signal raw_opcode       : std_logic_vector(6 downto 0);
    signal raw_imm_j        : std_logic_vector(20 downto 0);
    signal fetch_imm_j      : std_logic_vector(31 downto 0);

    -- Segnali verso/da Instruction Queue
    signal queue_push       : std_logic;
    signal queue_push_pc    : std_logic_vector(31 downto 0);
    signal queue_push_instr : std_logic_vector(31 downto 0);
    signal queue_pop        : std_logic;
    signal queue_empty      : std_logic;
    signal queue_full       : std_logic;
    signal queue_front_pc   : std_logic_vector(31 downto 0);
    signal queue_front_instr: std_logic_vector(31 downto 0);

    -- Segnali Decode/Issue
    signal instr            : std_logic_vector(31 downto 0);
    signal dec_issue_pc     : unsigned(31 downto 0);

    signal opcode           : std_logic_vector(6 downto 0);
    signal rd               : std_logic_vector(4 downto 0);
    signal funct3           : std_logic_vector(2 downto 0);
    signal rs1              : std_logic_vector(4 downto 0);
    signal rs2              : std_logic_vector(4 downto 0);
    signal funct7           : std_logic_vector(6 downto 0);

    signal raw_imm_i        : std_logic_vector(11 downto 0);
    signal raw_imm_s        : std_logic_vector(11 downto 0);
    signal raw_imm_b        : std_logic_vector(12 downto 0);

    signal imm_i            : std_logic_vector(31 downto 0);
    signal imm_s            : std_logic_vector(31 downto 0);
    signal imm_b            : std_logic_vector(31 downto 0);

    signal valid_instr      : std_logic;
    signal is_mul_op        : std_logic;
    signal is_lsu_op        : std_logic;
    signal is_store_op      : std_logic;
    signal is_branch        : std_logic;
    signal is_jal           : std_logic;
    signal use_imm          : std_logic;
    signal decoded_op       : alu_op_t;
    signal can_issue        : std_logic;

    -- Segnali specifici della predizione dinamica BHT in Fetch
    signal fetch_imm_b, prediction_target : std_logic_vector(31 downto 0); -- Offset B-type in fetch e target predetto
    signal fetch_branch, prediction, queue_prediction : std_logic;         -- Flag BEQ in fetch, predizione e uscita dalla IQ
begin
    -- Pre-estrazione immediato B-type e controllo BEQ direttamente sull'istruzione appena letta in Fetch
    fetch_imm_b <= std_logic_vector(resize(signed(raw_fetch_instr(31) & raw_fetch_instr(7) &
                         raw_fetch_instr(30 downto 25) & raw_fetch_instr(11 downto 8) & '0'),32));
    fetch_branch <= '1' when raw_opcode = OPCODE_B_TYPE and
                            raw_fetch_instr(14 downto 12) = "000" else '0';

    -- Istanza condizionale della BHT (abilitata da BHT_ENABLED; default ENABLE_PREDICTOR del package)
    dynamic_prediction : if BHT_ENABLED generate
        u_predictor : entity work.branch_predictor_2bit
            port map(clk=>clk, rst=>rst, fetch_pc=>std_logic_vector(fetch_pc),
                     is_branch=>fetch_branch, branch_imm=>fetch_imm_b,
                     predict_taken=>prediction, predict_target=>prediction_target,
                     update_valid=>predictor_update, update_pc=>predictor_pc,
                     update_taken=>predictor_taken);
    end generate;

    -- Fallback statico Not-Taken quando BHT_ENABLED=false
    static_prediction : if not BHT_ENABLED generate
        prediction <= '0';
        prediction_target <= (others=>'0');
    end generate;

    issue_pred_taken <= queue_prediction; -- Propaga la predizione dell'istruzione in testa verso il ROB al momento dell'Issue

    -- Lettura ROM combinatoria (la sentinella 0x00000000 ferma il fetch)
    process(all)
    begin
        raw_fetch_instr <= (others => '0');
        if fetch_pc < 128 and fetch_pc(1 downto 0) = "00" then
            raw_fetch_instr <= PROGRAM_ROMS(program_select)(to_integer(fetch_pc(6 downto 2)));
            -- STRESS conserva lo stesso codice: si parametrizza solo ADDI x2,x0,N (PC=4).
            if program_select = PROG_STRESS and fetch_pc = 4 then
                raw_fetch_instr <= std_logic_vector(to_unsigned(STRESS_ITERATIONS, 12)) & x"00113";
            end if;
        end if;
    end process;

    fetch_valid <= '1' when (raw_fetch_instr /= x"00000000") else '0';

    raw_opcode  <= raw_fetch_instr(6 downto 0);
    raw_imm_j   <= raw_fetch_instr(31) & raw_fetch_instr(19 downto 12) & raw_fetch_instr(20) & raw_fetch_instr(30 downto 21) & '0';
    fetch_imm_j <= std_logic_vector(resize(signed(raw_imm_j), 32));

    queue_push       <= fetch_valid and (not queue_full) and (not flush);
    queue_push_pc    <= std_logic_vector(fetch_pc);
    queue_push_instr <= raw_fetch_instr;

    -- Aggiornamento sincrono del Fetch PC: segue nell'ordine flush -> JAL -> predizione BHT -> PC+4
    process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                fetch_pc <= (others => '0');
            elsif flush = '1' then
                -- Ripartenza sul percorso corretto (target se BEQ presa, PC+4 se BEQ predetta Taken ma non presa)
                fetch_pc <= unsigned(flush_pc);
            elsif queue_push = '1' then
                if raw_opcode = OPCODE_J_TYPE then
                    -- Salto incondizionato JAL risolto gia in Fetch
                    fetch_pc <= unsigned(signed(fetch_pc) + signed(fetch_imm_j));
                elsif prediction = '1' then
                    -- BHT ha predetto Taken: salta subito al target speculativo senza aspettare l'esecuzione della BEQ
                    fetch_pc <= unsigned(prediction_target);
                else
                    fetch_pc <= fetch_pc + 4;
                end if;
            end if;
        end if;
    end process;

    -- Coda IQ4 estesa: trasporta anche il bit di predizione abbinato a ciascuna istruzione
    u_queue : entity work.instruction_queue
        generic map (
            DEPTH => QUEUE_DEPTH
        )
        port map (
            clk              => clk,
            rst              => rst,
            flush            => flush,
            push             => queue_push,
            push_pc          => queue_push_pc,
            push_instr       => queue_push_instr,
            push_pred_taken  => prediction,
            front_pred_taken => queue_prediction,
            pop              => queue_pop,
            empty            => queue_empty,
            full             => queue_full,
            front_pc         => queue_front_pc,
            front_instr      => queue_front_instr
        );

    instr        <= queue_front_instr;
    dec_issue_pc <= unsigned(queue_front_pc);

    issue_pc     <= queue_front_pc;

    pc_out       <= queue_front_pc when queue_empty = '0' else std_logic_vector(fetch_pc);

    -- Estrazione campi RISC-V dall'istruzione in testa alla IQ4
    opcode   <= instr(6 downto 0);
    rd       <= instr(11 downto 7);
    funct3   <= instr(14 downto 12);
    rs1      <= instr(19 downto 15);
    rs2      <= instr(24 downto 20);
    funct7   <= instr(31 downto 25);

    raw_imm_i <= instr(31 downto 20);
    raw_imm_s <= instr(31 downto 25) & instr(11 downto 7);
    raw_imm_b <= instr(31) & instr(7) & instr(30 downto 25) & instr(11 downto 8) & '0';

    imm_i     <= std_logic_vector(resize(signed(raw_imm_i), 32));
    imm_s     <= std_logic_vector(resize(signed(raw_imm_s), 32));
    imm_b     <= std_logic_vector(resize(signed(raw_imm_b), 32));

    rf_rs1_addr  <= rs1;
    rf_rs2_addr  <= rs2;
    rat_rs1_addr <= rs1;
    rat_rs2_addr <= rs2;
    rs1_rob_tag  <= rat_rs1_tag;
    rs2_rob_tag  <= rat_rs2_tag;

    -- Decoder del sottoinsieme implementato; un'istruzione non supportata blocca la testa IQ, senza trap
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

        if opcode = OPCODE_R_TYPE and funct3 = "000" then
            valid_instr <= '1';
            if funct7 = FUNCT7_M_EXT then
                decoded_op <= ALU_MUL;
                is_mul_op  <= '1';
            elsif funct7 = FUNCT7_SUB then
                decoded_op <= ALU_SUB;
            elsif funct7 = FUNCT7_ADD then
                decoded_op <= ALU_ADD;
            else
                valid_instr <= '0';
            end if;

        elsif opcode = OPCODE_I_TYPE and funct3 = "000" then
            valid_instr <= '1';
            use_imm     <= '1';
            decoded_op  <= ALU_ADD;

        elsif opcode = OPCODE_LOAD and funct3 = "010" then
            valid_instr <= '1';
            is_lsu_op   <= '1';
            decoded_op  <= ALU_LW;

        elsif opcode = OPCODE_STORE and funct3 = "010" then
            valid_instr <= '1';
            is_lsu_op   <= '1';
            is_store_op <= '1';
            decoded_op  <= ALU_SW;

        elsif opcode = OPCODE_B_TYPE and funct3 = "000" then
            valid_instr <= '1';
            is_branch   <= '1';
            decoded_op  <= ALU_BEQ;

        elsif opcode = OPCODE_J_TYPE then
            valid_instr <= '1';
            is_jal      <= '1';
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
        issue_alu_we    <= '0';
        issue_mul_we    <= '0';
        issue_lsu_we    <= '0';
        issue_rob_we    <= '0';
        can_issue       <= '0';

        issue_tag       <= alloc_rob_tag;
        issue_op        <= decoded_op;
        issue_is_branch <= is_branch;
        issue_is_store  <= is_store_op;

        issue_target    <= std_logic_vector(unsigned(signed(dec_issue_pc) + signed(imm_b)));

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

        -- JAL usa PC e 4 per calcolare il link; gli altri operandi si cercano in RF, ROB, CDB, poi si attende il tag.
        if is_jal = '1' then
            issue_vj      <= std_logic_vector(dec_issue_pc);
            issue_qj_busy <= '0';
            issue_qj_tag  <= (others => '0');
        elsif rat_rs1_busy = '0' then
            issue_vj      <= rf_rs1_data;
            issue_qj_busy <= '0';
            issue_qj_tag  <= (others => '0');
        elsif rs1_rob_ready = '1' then
            issue_vj      <= rs1_rob_value;
            issue_qj_busy <= '0';
            issue_qj_tag  <= (others => '0');
        elsif cdb_valid = '1' and cdb_tag = rat_rs1_tag then
            issue_vj      <= cdb_value;
            issue_qj_busy <= '0';
            issue_qj_tag  <= (others => '0');
        else
            issue_vj      <= (others => '0');
            issue_qj_busy <= '1';
            issue_qj_tag  <= rat_rs1_tag;
        end if;

        if is_jal = '1' then
            issue_vk      <= std_logic_vector(to_unsigned(4, 32));
            issue_qk_busy <= '0';
            issue_qk_tag  <= (others => '0');
        elsif use_imm = '1' then
            issue_vk      <= imm_i;
            issue_qk_busy <= '0';
            issue_qk_tag  <= (others => '0');
        elsif rat_rs2_busy = '0' then
            issue_vk      <= rf_rs2_data;
            issue_qk_busy <= '0';
            issue_qk_tag  <= (others => '0');
        elsif rs2_rob_ready = '1' then
            issue_vk      <= rs2_rob_value;
            issue_qk_busy <= '0';
            issue_qk_tag  <= (others => '0');
        elsif cdb_valid = '1' and cdb_tag = rat_rs2_tag then
            issue_vk      <= cdb_value;
            issue_qk_busy <= '0';
            issue_qk_tag  <= (others => '0');
        else
            issue_vk      <= (others => '0');
            issue_qk_busy <= '1';
            issue_qk_tag  <= rat_rs2_tag;
        end if;
    end process;

    queue_pop <= can_issue;

end architecture rtl;
