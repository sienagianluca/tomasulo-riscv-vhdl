-- ROB esteso: supporta recupero bidirezionale dalla BHT (Taken/Not-Taken) e Store-to-Load Forwarding tramite lsu_forwarding_unit.
-- Progetto originale di Riccardo Danei; revisione correttiva commentata.

library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;
use work.tomasulo_pkg.all;

entity rob is
    port (
        clk              : in  std_logic;
        rst              : in  std_logic;

        -- Allocazione in coda all'Issue
        rob_full         : out std_logic;
        alloc_rob_tag    : out std_logic_vector(TAG_BITS-1 downto 0);
        issue_we         : in  std_logic;
        issue_pc         : in  std_logic_vector(31 downto 0);
        issue_rd         : in  std_logic_vector(4 downto 0);
        issue_is_branch  : in  std_logic;
        issue_is_store   : in  std_logic;
        issue_pred_taken : in std_logic := '0';                -- Esito predetto dalla BHT al momento del Fetch
        issue_target     : in  std_logic_vector(31 downto 0);

        -- Lettura operandi pronti nel ROB
        rs1_rob_tag      : in  std_logic_vector(TAG_BITS-1 downto 0);
        rs1_rob_ready    : out std_logic;
        rs1_rob_value    : out std_logic_vector(31 downto 0);
        rs2_rob_tag      : in  std_logic_vector(TAG_BITS-1 downto 0);
        rs2_rob_ready    : out std_logic;
        rs2_rob_value    : out std_logic_vector(31 downto 0);

        -- Completamento dal CDB
        cdb_valid        : in  std_logic;
        cdb_tag          : in  std_logic_vector(TAG_BITS-1 downto 0);
        cdb_value        : in  std_logic_vector(31 downto 0);
        cdb_addr         : in  std_logic_vector(31 downto 0);

        -- Interfaccia con LSU per disambiguazione e forwarding STLF
        lsu_check_tag    : in  std_logic_vector(TAG_BITS-1 downto 0);
        lsu_check_addr   : in  std_logic_vector(31 downto 0);
        lsu_load_safe    : out std_logic;                      -- '1' se accesso RAM pulito OPPURE forwarding dal ROB riuscito
        lsu_forward_hit  : out std_logic;                      -- '1' = il dato viene dal ROB invece che da data_mem
        lsu_forward_data : out std_logic_vector(31 downto 0);  -- Dato inoltrato alla load dalla store nel ROB

        -- Uscite di Commit ordinato
        commit_ack       : out std_logic;
        commit_we        : out std_logic;
        commit_pc        : out std_logic_vector(31 downto 0);
        commit_rd        : out std_logic_vector(4 downto 0);
        commit_value     : out std_logic_vector(31 downto 0);
        commit_tag       : out std_logic_vector(TAG_BITS-1 downto 0);
        commit_is_branch : out std_logic;

        commit_mem_we    : out std_logic;
        commit_mem_addr  : out std_logic_vector(31 downto 0);
        commit_mem_wdata : out std_logic_vector(31 downto 0);

        -- Recovery su misprediction (sia da Not-Taken->Taken sia da Taken->Not-Taken)
        flush_out        : out std_logic;
        flush_pc_out     : out std_logic_vector(31 downto 0)
    );
end entity rob;

architecture rtl of rob is

    -- Entry estesa del ROB con campo pred_taken per confrontarlo con l'esito reale al commit
    type rob_entry_t is record
        busy       : std_logic;
        ready      : std_logic;
        is_branch  : std_logic;
        is_store   : std_logic;
        pred_taken : std_logic;                        -- Predizione BHT memorizzata per verificare l'eventuale misprediction
        pc         : std_logic_vector(31 downto 0);
        rd         : std_logic_vector(4 downto 0);
        value      : std_logic_vector(31 downto 0);
        target     : std_logic_vector(31 downto 0);
    end record;

    constant EMPTY_ROB_ENTRY : rob_entry_t := (
        busy       => '0',
        ready      => '0',
        is_branch  => '0',
        is_store   => '0',
        pred_taken => '0',
        pc         => (others => '0'),
        rd         => (others => '0'),
        value      => (others => '0'),
        target     => (others => '0')
    );

    type rob_array_t is array (0 to ROB_DEPTH-1) of rob_entry_t;
    signal rob_table : rob_array_t := (others => EMPTY_ROB_ENTRY);

    signal head_ptr   : unsigned(TAG_BITS-1 downto 0) := (others => '0');
    signal tail_ptr   : unsigned(TAG_BITS-1 downto 0) := (others => '0');
    signal count      : integer range 0 to ROB_DEPTH := 0;

    signal head_value, head_address : std_logic_vector(31 downto 0); -- Valore e indirizzo dell'entry in testa al ROB
    signal head_ready : std_logic;
    signal do_reg_we  : std_logic;
    signal do_mem_we  : std_logic;
    signal do_flush   : std_logic;

    -- Bus appiattiti per esportare tutte le entry ROB alla CAM di Store-to-Load Forwarding
    signal store_busy, store_kind, store_ready : std_logic_vector(ROB_DEPTH-1 downto 0);
    signal store_addresses, store_values : std_logic_vector(ROB_DEPTH*32-1 downto 0);
    signal can_read_ram, forward_hit, forwarding_stall, conservative_safe : std_logic;
    signal forward_value : std_logic_vector(31 downto 0);
begin
    -- Impacchetta lo stato di tutte le 8 entry ROB verso l'unita di forwarding;
    -- ready='1' garantisce insieme sia indirizzo (target) sia dato (value) della SW sul CDB.
    stores : for i in 0 to ROB_DEPTH-1 generate
        store_busy(i) <= rob_table(i).busy;
        store_kind(i) <= rob_table(i).is_store;
        store_ready(i) <= rob_table(i).ready;
        store_addresses((i+1)*32-1 downto i*32) <= rob_table(i).target;
        store_values((i+1)*32-1 downto i*32) <= rob_table(i).value;
    end generate;

    -- Unita CAM di Store-to-Load Forwarding
    u_forwarding : entity work.lsu_forwarding_unit
        generic map(ROB_DEPTH=>ROB_DEPTH, TAG_BITS=>TAG_BITS)
        port map(load_req=>'1', load_tag=>lsu_check_tag, load_addr=>lsu_check_addr,
                 rob_head_tag=>std_logic_vector(head_ptr), rob_entry_busy=>store_busy,
                 rob_entry_is_store=>store_kind, rob_entry_addr_val=>store_ready,
                 rob_entry_data_val=>store_ready, rob_entry_addrs=>store_addresses,
                 rob_entry_datas=>store_values, forward_hit=>forward_hit,
                 forward_data=>forward_value, can_access_mem=>can_read_ram,
                 stall_on_store=>forwarding_stall);

    -- Se ENABLE_FORWARDING=true, la load puo partire sia con via libera RAM sia con forward hit diretto
    lsu_load_safe    <= (forward_hit or can_read_ram) when ENABLE_FORWARDING else conservative_safe;
    lsu_forward_hit  <= forward_hit when ENABLE_FORWARDING else '0';
    lsu_forward_data <= forward_value;

    assert ROB_DEPTH >= 2 and ROB_DEPTH = 2**TAG_BITS
        report "ROB_DEPTH deve essere una potenza di due >= 2" severity failure;
    assert NUM_ALU_RS > 0 and NUM_MUL_RS > 0 and NUM_LSU_RS > 0 and MUL_LATENCY > 0 and QUEUE_DEPTH > 0
        report "Dimensioni e latenze devono essere positive" severity failure;

    rob_full      <= '1' when count = ROB_DEPTH else '0';
    alloc_rob_tag <= std_logic_vector(tail_ptr);

    head_ready   <= rob_table(to_integer(head_ptr)).busy and rob_table(to_integer(head_ptr)).ready;
    head_value   <= rob_table(to_integer(head_ptr)).value;
    head_address <= rob_table(to_integer(head_ptr)).target;

    do_reg_we     <= '1' when (head_ready = '1' and
                               rob_table(to_integer(head_ptr)).is_branch = '0' and
                               rob_table(to_integer(head_ptr)).is_store = '0' and
                               unsigned(rob_table(to_integer(head_ptr)).rd) /= 0)
                         else '0';

    do_mem_we     <= '1' when (head_ready = '1' and
                               rob_table(to_integer(head_ptr)).is_store = '1')
                         else '0';

    -- Misprediction bidirezionale: il flush scatta ogni volta che l'esito reale head_value(0) != predizione salvata!
    do_flush      <= '1' when (head_ready = '1' and
                               rob_table(to_integer(head_ptr)).is_branch = '1' and
                               head_value(0) /= rob_table(to_integer(head_ptr)).pred_taken)
                         else '0';

    commit_ack       <= head_ready;
    commit_we        <= do_reg_we;
    commit_pc        <= rob_table(to_integer(head_ptr)).pc;
    commit_rd        <= rob_table(to_integer(head_ptr)).rd;
    commit_value     <= head_value;
    commit_tag       <= std_logic_vector(head_ptr);
    commit_is_branch <= '1' when (head_ready = '1' and rob_table(to_integer(head_ptr)).is_branch = '1') else '0';

    commit_mem_we    <= do_mem_we;
    commit_mem_addr  <= head_address;
    commit_mem_wdata <= head_value;

    flush_out        <= do_flush;
    -- Se il salto era preso (predetto NT) va a head_address; se era non preso (predetto Taken) torna a PC+4!
    flush_pc_out <= head_address
                    when head_value(0) = '1'
                    else std_logic_vector(unsigned(rob_table(to_integer(head_ptr)).pc)+4);

    rs1_rob_ready <= rob_table(to_integer(unsigned(rs1_rob_tag))).ready;
    rs1_rob_value <= rob_table(to_integer(unsigned(rs1_rob_tag))).value;

    rs2_rob_ready <= rob_table(to_integer(unsigned(rs2_rob_tag))).ready;
    rs2_rob_value <= rob_table(to_integer(unsigned(rs2_rob_tag))).value;

    -- Logica conservativa classica mantenuta per riferimento quando ENABLE_FORWARDING = false
    process(rob_table, head_ptr, lsu_check_tag, lsu_check_addr)
        variable head_v      : integer;
        variable check_tag_v : integer;
        variable is_older    : boolean;
        variable safe        : std_logic;
    begin
        head_v      := to_integer(head_ptr);
        check_tag_v := to_integer(unsigned(lsu_check_tag));
        safe        := '1';

        for i in 0 to ROB_DEPTH-1 loop
            if rob_table(i).busy = '1' and rob_table(i).is_store = '1' then
                if head_v <= check_tag_v then
                    is_older := (i >= head_v and i < check_tag_v);
                else
                    is_older := (i >= head_v or i < check_tag_v);
                end if;

                if is_older then
                    if rob_table(i).ready = '0' then
                        safe := '0';
                    elsif rob_table(i).target = lsu_check_addr then
                        safe := '0';
                    end if;
                end if;
            end if;
        end loop;

        conservative_safe <= safe;
    end process;

    -- Processo sincrono circolare di ROB (flush, CDB completion, commit, issue)
    process(clk)
        variable next_count : integer range 0 to ROB_DEPTH;
        variable cdb_idx    : integer range 0 to ROB_DEPTH-1;
        variable head_idx   : integer range 0 to ROB_DEPTH-1;
        variable tail_idx   : integer range 0 to ROB_DEPTH-1;
    begin
        if rising_edge(clk) then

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

                if cdb_valid = '1' then
                    if rob_table(cdb_idx).busy = '1' then
                        rob_table(cdb_idx).value <= cdb_value;
                        if rob_table(cdb_idx).is_store = '1' then
                            rob_table(cdb_idx).target <= cdb_addr;
                        end if;
                        rob_table(cdb_idx).ready <= '1';
                    end if;
                end if;

                if head_ready = '1' then
                    rob_table(head_idx) <= EMPTY_ROB_ENTRY;
                    head_ptr            <= head_ptr + 1;
                    next_count          := next_count - 1;
                end if;

                if issue_we = '1' then
                    rob_table(tail_idx).busy       <= '1';
                    rob_table(tail_idx).ready      <= '0';
                    rob_table(tail_idx).pred_taken <= issue_pred_taken; -- Salva la predizione della BHT per il commit
                    rob_table(tail_idx).is_branch  <= issue_is_branch;
                    rob_table(tail_idx).is_store   <= issue_is_store;
                    rob_table(tail_idx).pc         <= issue_pc;
                    rob_table(tail_idx).rd         <= issue_rd;
                    rob_table(tail_idx).value      <= (others => '0');
                    rob_table(tail_idx).target     <= issue_target;
                    tail_ptr                       <= tail_ptr + 1;
                    next_count                     := next_count + 1;
                end if;

                count <= next_count;
            end if;
        end if;
    end process;

    -- [BRANCH PREDICTION] riporta predizione, esito e miss effettivi.
    -- Le etichette ROB TRACE sono storiche; il PC di recovery corretto e flush_pc_out.
    -- pragma synthesis_off
    rob_commit_trace_proc : process(clk)
    begin
        if rising_edge(clk) then
            if rst = '0' and head_ready = '1' then
                if rob_table(to_integer(head_ptr)).is_branch = '1' then
                    report "[BRANCH PREDICTION] pc=" & to_hstring(rob_table(to_integer(head_ptr)).pc) &
                           " predicted=" & std_logic'image(rob_table(to_integer(head_ptr)).pred_taken) &
                           " actual=" & std_logic'image(head_value(0)) &
                           " miss=" & std_logic'image(do_flush);
                end if;
                if do_reg_we = '1' then
                    report "[ROB TRACE] COMMIT REG: PC=0x" & to_hstring(unsigned(rob_table(to_integer(head_ptr)).pc)) &
                           " | rd=x" & integer'image(to_integer(unsigned(rob_table(to_integer(head_ptr)).rd))) &
                           " | val=" & integer'image(to_integer(signed(head_value)))
                           severity note;
                elsif do_mem_we = '1' then
                    report "[ROB TRACE] COMMIT MEM: PC=0x" & to_hstring(unsigned(rob_table(to_integer(head_ptr)).pc)) &
                           " | addr=" & integer'image(to_integer(unsigned(head_address))) &
                           " | val=" & integer'image(to_integer(signed(head_value)))
                           severity note;
                elsif do_flush = '1' then
                    report "[ROB TRACE] FLUSH (BEQ Mispredict): PC=0x" & to_hstring(unsigned(rob_table(to_integer(head_ptr)).pc)) &
                           " | redirect target=0x" & to_hstring(unsigned(head_address))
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
