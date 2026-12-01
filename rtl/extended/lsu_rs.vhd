-- LSU (versione estesa): aggiunge il mux di Store-to-Load Forwarding (STLF) dal ROB per anticipare le load collidenti.
-- Progetto originale di Riccardo Danei; revisione correttiva commentata.

library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;
use work.tomasulo_pkg.all;

entity lsu_rs is
    port (
        clk              : in  std_logic;                          -- Clock di sistema
        rst              : in  std_logic;                          -- Reset sincrono
        flush            : in  std_logic;                          -- Svuota stazioni speculative su flush

        lsu_rs_full      : out std_logic;                          -- Stallo di issue se tutte le 4 stazioni sono piene

        -- Issue dal dispatcher
        issue_we         : in  std_logic;
        issue_op         : in  alu_op_t;
        issue_rd         : in  std_logic_vector(4 downto 0);
        issue_tag        : in  std_logic_vector(TAG_BITS-1 downto 0);
        issue_vj         : in  std_logic_vector(31 downto 0);
        issue_vk         : in  std_logic_vector(31 downto 0);
        issue_qj_busy    : in  std_logic;
        issue_qj_tag     : in  std_logic_vector(TAG_BITS-1 downto 0);
        issue_qk_busy    : in  std_logic;
        issue_qk_tag     : in  std_logic_vector(TAG_BITS-1 downto 0);
        issue_imm        : in  std_logic_vector(31 downto 0);

        -- Snoop sul Common Data Bus
        cdb_valid        : in  std_logic;
        cdb_tag          : in  std_logic_vector(TAG_BITS-1 downto 0);
        cdb_value        : in  std_logic_vector(31 downto 0);

        -- Disambiguazione e forwarding con il ROB + lsu_forwarding_unit
        lsu_check_tag    : out std_logic_vector(TAG_BITS-1 downto 0); -- Tag della load candidata
        lsu_check_addr   : out std_logic_vector(31 downto 0);      -- Indirizzo della load candidata
        lsu_load_safe    : in  std_logic;                          -- '1' se puo leggere la RAM oppure fare forward dal ROB
        lsu_forward_hit  : in std_logic;                           -- '1' se il dato viene dal ROB invece che dalla RAM
        lsu_forward_data : in std_logic_vector(31 downto 0);       -- Valore inoltrato dalla store collidente nel ROB
        -- Il tag di testa permette di confrontare l'eta anche dopo il wrap.
        rob_head_tag     : in  std_logic_vector(TAG_BITS-1 downto 0);

        -- RAM letta in combinatorio; il dato e selezionato solo in assenza di forwarding
        mem_raddr        : out std_logic_vector(31 downto 0);
        mem_rdata        : in  std_logic_vector(31 downto 0);

        lsu_cdb_stall    : in  std_logic;                          -- Stallo dalla priorita MUL sul CDB

        -- Uscita registrata verso arbitro CDB
        lsu_done         : out std_logic;
        lsu_tag          : out std_logic_vector(TAG_BITS-1 downto 0);
        lsu_value        : out std_logic_vector(31 downto 0);
        lsu_addr         : out std_logic_vector(31 downto 0);
        lsu_dest         : out std_logic_vector(4 downto 0)
    );
end entity lsu_rs;

architecture rtl of lsu_rs is

    type lsu_entry_t is record
        busy     : std_logic;
        in_exec  : std_logic;
        is_store : std_logic;
        rob_tag  : std_logic_vector(TAG_BITS-1 downto 0);
        vj       : std_logic_vector(31 downto 0);
        vk       : std_logic_vector(31 downto 0);
        qj_busy  : std_logic;
        qj_tag   : std_logic_vector(TAG_BITS-1 downto 0);
        qk_busy  : std_logic;
        qk_tag   : std_logic_vector(TAG_BITS-1 downto 0);
        offset   : std_logic_vector(31 downto 0);
        dest     : std_logic_vector(4 downto 0);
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

    type lsu_array_t is array (0 to NUM_LSU_RS-1) of lsu_entry_t;
    signal stations : lsu_array_t := (others => EMPTY_LSU_RS);

    signal free_idx       : integer range 0 to NUM_LSU_RS-1;

    signal sel_exec_valid : std_logic;
    signal sel_exec_idx   : integer range 0 to NUM_LSU_RS-1;
    signal sel_exec_tag   : std_logic_vector(TAG_BITS-1 downto 0);
    signal sel_exec_val   : std_logic_vector(31 downto 0);
    signal sel_exec_addr  : std_logic_vector(31 downto 0);
    signal sel_exec_dest  : std_logic_vector(4 downto 0);

begin

    -- Ricerca primo slot libero nella LSU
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

        lsu_rs_full <= not found_free;
    end process;

    -- Selezione load per eta nel ROB (anti-deadlock) + priorita store + mux di forwarding STLF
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
        oldest_age     := ROB_DEPTH;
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

        -- Sceglie la load piu vecchia (distanza minima da rob_head_tag) fra quelle con base pronta
        for i in 0 to NUM_LSU_RS-1 loop
            if stations(i).busy = '1' and stations(i).in_exec = '0' and
               stations(i).is_store = '0' and stations(i).qj_busy = '0' then
                age := to_integer(unsigned(stations(i).rob_tag) - unsigned(rob_head_tag));
                if age < oldest_age then
                    oldest_age     := age;
                    cand_lw_found  := '1';
                    cand_lw_idx    := i;
                    cand_lw_addr   := std_logic_vector(signed(stations(i).vj) + signed(stations(i).offset));
                    lsu_check_tag  <= stations(i).rob_tag;
                    lsu_check_addr <= cand_lw_addr;
                end if;
            end if;
        end loop;

        mem_raddr <= cand_lw_addr;

        if lsu_cdb_stall = '0' then
            -- Le store pronte passano sempre per prime verso il ROB (rende disponibili prima indirizzo e dato anche al forwarding!)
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
                    sel_exec_val   <= stations(i).vk;
                    sel_exec_addr  <= sw_addr;
                    sel_exec_dest  <= (others => '0');
                end if;
            end loop;

            -- Load autorizzata: lsu_load_safe vale '1' sia su accesso RAM pulito sia su hit di Store-to-Load Forwarding
            if found_exec = '0' and cand_lw_found = '1' and lsu_load_safe = '1' then
                found_exec     := '1';
                sel_exec_valid <= '1';
                sel_exec_idx   <= cand_lw_idx;
                sel_exec_tag   <= stations(cand_lw_idx).rob_tag;
                -- Mux STLF: prende il dato direttamente dalla store nel ROB se lsu_forward_hit='1', altrimenti legge la RAM
                if lsu_forward_hit = '1' then
                    sel_exec_val <= lsu_forward_data;
                else
                    sel_exec_val <= mem_rdata;
                end if;
                sel_exec_addr  <= cand_lw_addr;
                sel_exec_dest  <= stations(cand_lw_idx).dest;
            end if;
        end if;
    end process;

    -- Processo sincrono: registra il completamento LSU verso il CDB, fa snoop CDB e alloca nuove istruzioni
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

                if lsu_cdb_stall = '0' then
                    lsu_done  <= sel_exec_valid;
                    lsu_tag   <= sel_exec_tag;
                    lsu_value <= sel_exec_val;
                    lsu_addr  <= sel_exec_addr;
                    lsu_dest  <= sel_exec_dest;
                end if;

                -- Solo simulazione: log del forwarding, limiti di 128 byte e allineamento a 4 byte
                -- synthesis translate_off
                if sel_exec_valid = '1' and stations(sel_exec_idx).is_store = '0' and lsu_forward_hit = '1' then
                    report "[STORE FORWARD] load_tag=" & integer'image(to_integer(unsigned(sel_exec_tag))) &
                           " addr=" & to_hstring(sel_exec_addr) & " value=" & to_hstring(sel_exec_val);
                end if;
                if sel_exec_valid = '1' then
                    assert unsigned(sel_exec_addr) < 128 and sel_exec_addr(1 downto 0) = "00"
                        report "Accesso LSU fuori RAM o non allineato" severity failure;
                end if;
                -- synthesis translate_on

                if sel_exec_valid = '1' then
                    stations(sel_exec_idx).in_exec <= '1';
                end if;

                for i in 0 to NUM_LSU_RS-1 loop
                    if stations(i).busy = '1' then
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
