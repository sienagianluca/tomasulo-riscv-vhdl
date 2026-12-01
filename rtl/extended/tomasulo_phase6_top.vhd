-- Top-level della variante estesa: collega predittore BHT a 2 bit (dispatcher <-> ROB) e Store-to-Load Forwarding (ROB <-> LSU).
-- Progetto originale di Riccardo Danei; revisione correttiva commentata.

library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;
use work.tomasulo_pkg.all;

entity tomasulo_phase6_top is
    generic (
        PROG_SEL : prog_sel_t := PROG_DOT_PRODUCT;
        STRESS_ITERATIONS : positive range 1 to 2047 := 12; -- Solo il limite del loop stress
        BHT_ENABLED : boolean := ENABLE_PREDICTOR -- Override per confrontare BHT e not-taken sullo stesso core
    );
    port (
        clk                  : in  std_logic;
        rst                  : in  std_logic;

        -- Porte di debug e osservazione eventi (identiche al core classico)
        dbg_pc               : out std_logic_vector(31 downto 0);
        dbg_cdb_valid        : out std_logic;
        dbg_cdb_tag          : out std_logic_vector(TAG_BITS-1 downto 0);
        dbg_cdb_value        : out std_logic_vector(31 downto 0);
        dbg_cdb_dest         : out std_logic_vector(4 downto 0);
        dbg_alu_cdb_stall    : out std_logic;
        dbg_lsu_cdb_stall    : out std_logic;

        dbg_commit_ack       : out std_logic;
        dbg_commit_pc        : out std_logic_vector(31 downto 0);
        dbg_commit_we        : out std_logic;
        dbg_commit_tag       : out std_logic_vector(TAG_BITS-1 downto 0);
        dbg_commit_rd        : out std_logic_vector(4 downto 0);
        dbg_commit_value     : out std_logic_vector(31 downto 0);
        dbg_commit_is_branch : out std_logic;

        dbg_mem_we           : out std_logic;
        dbg_mem_addr         : out std_logic_vector(31 downto 0);
        dbg_mem_wdata        : out std_logic_vector(31 downto 0);

        dbg_flush            : out std_logic;
        dbg_flush_pc         : out std_logic_vector(31 downto 0);

        dbg_issue_we         : out std_logic;
        dbg_issue_pc         : out std_logic_vector(31 downto 0);
        dbg_issue_tag        : out std_logic_vector(TAG_BITS-1 downto 0);
        dbg_dump             : in  std_logic := '0';
        program_select       : in prog_sel_t := PROG_SEL
    );
end entity tomasulo_phase6_top;

architecture rtl of tomasulo_phase6_top is

    -- Segnali aggiuntivi delle due estensioni (predizione BHT all'issue + hit/dato forwarding STLF)
    signal issue_prediction, lsu_forward_hit : std_logic;
    signal lsu_forward_data : std_logic_vector(31 downto 0);

    signal flush           : std_logic;
    signal flush_pc        : std_logic_vector(31 downto 0);

    signal alu_rs_full     : std_logic;
    signal mul_rs_full     : std_logic;
    signal lsu_rs_full     : std_logic;
    signal rob_full        : std_logic;
    signal alloc_rob_tag   : std_logic_vector(TAG_BITS-1 downto 0);

    signal rs1_rob_tag     : std_logic_vector(TAG_BITS-1 downto 0);
    signal rs1_rob_ready   : std_logic;
    signal rs1_rob_value   : std_logic_vector(31 downto 0);
    signal rs2_rob_tag     : std_logic_vector(TAG_BITS-1 downto 0);
    signal rs2_rob_ready   : std_logic;
    signal rs2_rob_value   : std_logic_vector(31 downto 0);

    signal rf_rs1_addr     : std_logic_vector(4 downto 0);
    signal rf_rs1_data     : std_logic_vector(31 downto 0);
    signal rf_rs2_addr     : std_logic_vector(4 downto 0);
    signal rf_rs2_data     : std_logic_vector(31 downto 0);

    signal rat_rs1_addr    : std_logic_vector(4 downto 0);
    signal rat_rs1_busy    : std_logic;
    signal rat_rs1_tag     : std_logic_vector(TAG_BITS-1 downto 0);
    signal rat_rs2_addr    : std_logic_vector(4 downto 0);
    signal rat_rs2_busy    : std_logic;
    signal rat_rs2_tag     : std_logic_vector(TAG_BITS-1 downto 0);

    signal issue_alu_we    : std_logic;
    signal issue_mul_we    : std_logic;
    signal issue_lsu_we    : std_logic;
    signal issue_rob_we    : std_logic;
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

    signal cdb_valid       : std_logic;
    signal cdb_tag         : std_logic_vector(TAG_BITS-1 downto 0);
    signal cdb_value       : std_logic_vector(31 downto 0);
    signal cdb_addr        : std_logic_vector(31 downto 0);
    signal cdb_dest        : std_logic_vector(4 downto 0);

    signal lsu_check_tag   : std_logic_vector(TAG_BITS-1 downto 0);
    signal lsu_check_addr  : std_logic_vector(31 downto 0);
    signal lsu_load_safe   : std_logic;

    signal mem_raddr       : std_logic_vector(31 downto 0);
    signal mem_rdata       : std_logic_vector(31 downto 0);
    signal commit_mem_we   : std_logic;
    signal commit_mem_addr : std_logic_vector(31 downto 0);
    signal commit_mem_wdata: std_logic_vector(31 downto 0);

    signal commit_ack       : std_logic;
    signal commit_pc        : std_logic_vector(31 downto 0);
    signal commit_we        : std_logic;
    signal commit_rd        : std_logic_vector(4 downto 0);
    signal commit_value     : std_logic_vector(31 downto 0);
    signal commit_tag       : std_logic_vector(TAG_BITS-1 downto 0);
    signal commit_is_branch : std_logic;

begin

    -- Dispatcher esteso con BHT: invia issue_prediction al ROB e riceve gli aggiornamenti al commit di ogni branch
    u_dispatcher : entity work.inst_mem_dispatcher
        generic map (
            PROG_SEL => PROG_SEL,
            STRESS_ITERATIONS => STRESS_ITERATIONS,
            BHT_ENABLED => BHT_ENABLED
        )
        port map (
            clk              => clk,
            rst              => rst,
            program_select   => program_select,
            flush            => flush,
            flush_pc         => flush_pc,
            alu_rs_full      => alu_rs_full,
            mul_rs_full      => mul_rs_full,
            lsu_rs_full      => lsu_rs_full,
            rob_full         => rob_full,
            alloc_rob_tag    => alloc_rob_tag,
            rs1_rob_tag      => rs1_rob_tag,
            rs1_rob_ready    => rs1_rob_ready,
            rs1_rob_value    => rs1_rob_value,
            rs2_rob_tag      => rs2_rob_tag,
            rs2_rob_ready    => rs2_rob_ready,
            rs2_rob_value    => rs2_rob_value,
            rf_rs1_addr      => rf_rs1_addr,
            rf_rs1_data      => rf_rs1_data,
            rf_rs2_addr      => rf_rs2_addr,
            rf_rs2_data      => rf_rs2_data,
            rat_rs1_addr     => rat_rs1_addr,
            rat_rs1_busy     => rat_rs1_busy,
            rat_rs1_tag      => rat_rs1_tag,
            rat_rs2_addr     => rat_rs2_addr,
            rat_rs2_busy     => rat_rs2_busy,
            rat_rs2_tag      => rat_rs2_tag,
            cdb_valid        => cdb_valid,
            cdb_tag          => cdb_tag,
            cdb_value        => cdb_value,
            issue_alu_we     => issue_alu_we,
            issue_mul_we     => issue_mul_we,
            issue_lsu_we     => issue_lsu_we,
            issue_rob_we     => issue_rob_we,
            issue_pc         => issue_pc,
            issue_op         => issue_op,
            issue_rd         => issue_rd,
            issue_tag        => issue_tag,
            issue_is_branch  => issue_is_branch,
            issue_is_store   => issue_is_store,
            issue_pred_taken => issue_prediction,
            predictor_update => commit_is_branch,  -- Addestra la BHT solo quando la BEQ ritira in ordine
            predictor_pc     => commit_pc,
            predictor_taken  => commit_value(0),   -- Bit 0 = esito effettivo del confronto BEQ
            issue_target     => issue_target,
            issue_imm        => issue_imm,
            issue_vj         => issue_vj,
            issue_vk         => issue_vk,
            issue_qj_busy    => issue_qj_busy,
            issue_qj_tag     => issue_qj_tag,
            issue_qk_busy    => issue_qk_busy,
            issue_qk_tag     => issue_qk_tag,
            pc_out           => dbg_pc
        );

    -- ROB esteso con confronto predizione BHT e unita CAM di Store-to-Load Forwarding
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
            issue_pred_taken => issue_prediction,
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
            lsu_forward_hit  => lsu_forward_hit,
            lsu_forward_data => lsu_forward_data,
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

    -- LSU estesa: riceve l'eventuale dato di forwarding STLF direttamente dal ROB
    u_lsu_rs : entity work.lsu_rs
        port map (
            clk              => clk,
            rst              => rst,
            flush            => flush,
            lsu_rs_full      => lsu_rs_full,
            issue_we         => issue_lsu_we,
            issue_op         => issue_op,
            issue_rd         => issue_rd,
            issue_tag        => issue_tag,
            issue_vj         => issue_vj,
            issue_vk         => issue_vk,
            issue_qj_busy    => issue_qj_busy,
            issue_qj_tag     => issue_qj_tag,
            issue_qk_busy    => issue_qk_busy,
            issue_qk_tag     => issue_qk_tag,
            issue_imm        => issue_imm,
            cdb_valid        => cdb_valid,
            cdb_tag          => cdb_tag,
            cdb_value        => cdb_value,
            lsu_check_tag    => lsu_check_tag,
            lsu_check_addr   => lsu_check_addr,
            lsu_load_safe    => lsu_load_safe,
            lsu_forward_hit  => lsu_forward_hit,
            lsu_forward_data => lsu_forward_data,
            rob_head_tag     => commit_tag,
            mem_raddr        => mem_raddr,
            mem_rdata        => mem_rdata,
            lsu_cdb_stall    => lsu_cdb_stall,
            lsu_done         => lsu_done,
            lsu_tag          => lsu_tag,
            lsu_value        => lsu_value,
            lsu_addr         => lsu_addr,
            lsu_dest         => lsu_dest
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
