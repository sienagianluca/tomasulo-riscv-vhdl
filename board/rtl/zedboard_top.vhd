library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.tomasulo_pkg.all;
use work.board_tests_pkg.all;
library unisim;
use unisim.vcomponents.all; -- Importa primitiva BUFG per il clock globale FPGA

-- Wrapper top-level per la ZedBoard: un solo core classico con selezione della ROM a runtime tramite pulsanti.
-- Usa esclusivamente la logica programmabile (PL), senza ARM, memoria DDR o bus AXI.
entity zedboard_top is
    generic (PROG_SEL           : prog_sel_t := PROG_DOT_PRODUCT; -- Primo programma avviato al power-on
             DEBOUNCE_CYCLES    : positive := 500_000;            -- 10 ms a 50 MHz per board_buttons
             RUN_TIMEOUT_CYCLES : positive := 50_000_000);        -- Watchdog: 1 secondo a 50 MHz prima di dichiarare FAIL
    port (
        clk_100 : in std_logic;                      -- Oscillatore della scheda a 100 MHz
        btn_l, btn_r : in std_logic;                  -- Pulsante sinistro/destro: programma precedente/successivo
        btn_c   : in std_logic;                      -- Pulsante centrale: reset attivo alto del processore
        led     : out std_logic_vector(7 downto 0);  -- LD7..LD2 = test 1..6 attivo, LD1 = OK, LD0 = ERRORE/TIMEOUT
        oled_dc, oled_res, oled_sclk, oled_sdin : out std_logic; -- Linee SPI + controllo verso il display OLED
        oled_vbat, oled_vdd : out std_logic                      -- Alimentazione OLED (attive basse)
    );
end entity;

architecture rtl of zedboard_top is
    -- L'oscillatore esterno resta a 100 MHz; un flip-flop divide per due generando 50 MHz
    -- distribuiti dal buffer globale BUFG su tutta l'alberatura di clock del core.
    signal clock_divider  : std_logic := '0';
    signal clock_core     : std_logic;

    signal button_levels, button_pressed : std_logic_vector(2 downto 0); -- Livelli e singoli impulsi dai 3 tasti
    signal active_program : prog_sel_t := PROG_SEL;                      -- Programma attualmente selezionato (1..6)
    signal selected_test  : std_logic_vector(2 downto 0);                -- Indice numerico 0..5 (usato anche su ILA)
    signal restart        : std_logic := '1';                            -- Impulso di reset per 1 ciclo al cambio test o avvio
    signal result_seen    : std_logic := '0';                            -- '1' appena osservata la store a RESULT_ADDRESS
    signal test_pass      : std_logic := '0';                            -- '1' se tutte le verifiche finali coincidono
    signal test_error     : std_logic := '0';                            -- '1' se il monitor rileva un errore o un timeout
    signal retired        : natural range 0 to 127 := 0;                 -- Contatore commit ricevuti dall'inizio del test
    signal run_timer      : natural range 0 to RUN_TIMEOUT_CYCLES-1 := 0;-- Contatore cicli per watchdog timeout
    signal reset_core     : std_logic;                                   -- Reset del core: restart OR pulsante centrale filtrato

    signal mem_we         : std_logic;                                   -- Abilitazione scrittura RAM dal commit
    signal mem_data       : std_logic_vector(31 downto 0);               -- Dato scritto in RAM al commit
    signal result_word    : std_logic_vector(31 downto 0) := (others => '0'); -- Parola risultato catturata per OLED/LED
    signal result_valid   : std_logic := '0';                            -- '1' al raggiungimento dell'ultimo commit o timeout

    -- Segnali di osservazione esportati dal core (collegati anche alle sonde dell'ILA tramite MARK_DEBUG)
    signal dbg_pc              : std_logic_vector(31 downto 0);
    signal dbg_cdb_valid       : std_logic;
    signal dbg_cdb_tag         : std_logic_vector(TAG_BITS-1 downto 0);
    signal dbg_cdb_value       : std_logic_vector(31 downto 0);
    signal dbg_cdb_dest        : std_logic_vector(4 downto 0);
    signal dbg_alu_cdb_stall   : std_logic;
    signal dbg_lsu_cdb_stall   : std_logic;
    signal dbg_commit_ack      : std_logic;
    signal dbg_commit_pc       : std_logic_vector(31 downto 0);
    signal dbg_commit_we       : std_logic;
    signal dbg_commit_tag      : std_logic_vector(TAG_BITS-1 downto 0);
    signal dbg_commit_rd       : std_logic_vector(4 downto 0);
    signal dbg_commit_value    : std_logic_vector(31 downto 0);
    signal dbg_commit_is_branch: std_logic;
    signal dbg_mem_addr        : std_logic_vector(31 downto 0);
    signal dbg_flush           : std_logic;
    signal dbg_flush_pc        : std_logic_vector(31 downto 0);
    signal dbg_issue_we        : std_logic;
    signal dbg_issue_pc        : std_logic_vector(31 downto 0);
    signal dbg_issue_tag       : std_logic_vector(TAG_BITS-1 downto 0);

    -- Attributo MARK_DEBUG: impedisce a Vivado di ottimizzare via i segnali e consente di agganciarvi le 27 sonde ILA
    attribute MARK_DEBUG : string;
    attribute MARK_DEBUG of reset_core, dbg_pc, dbg_cdb_valid, dbg_cdb_tag, dbg_cdb_value, dbg_cdb_dest, dbg_alu_cdb_stall, dbg_lsu_cdb_stall, dbg_commit_ack, dbg_commit_pc, dbg_commit_we, dbg_commit_tag, dbg_commit_rd, dbg_commit_value, dbg_commit_is_branch, dbg_mem_addr, dbg_flush, dbg_flush_pc, dbg_issue_we, dbg_issue_pc, dbg_issue_tag, mem_we, mem_data, result_word, result_valid, selected_test, test_pass : signal is "true";
begin
    -- Divisione per 2 dell'oscillatore da 100 MHz -> onda quadra a 50 MHz (duty cycle esatto 50%)
    process(clk_100)
    begin
        if rising_edge(clk_100) then
            clock_divider <= not clock_divider;
        end if;
    end process;
    clock_buffer : BUFG port map (I => clock_divider, O => clock_core); -- Buffer di distribuzione clock globale

    -- Filtraggio e sincronizzazione dei 3 tasti fisici della ZedBoard
    keys : entity work.board_buttons
        generic map (STABLE_CYCLES => DEBOUNCE_CYCLES)
        port map (clk     => clock_core,
                  buttons => btn_c & btn_l & btn_r,
                  levels  => button_levels,
                  pressed => button_pressed);

    -- Gestione menu programmi (BTNR avanza, BTNL arretra con wrap-around 1..6).
    -- Al cambio test emette 'restart' che resetta RAM, RF, RAT, ROB e IQ cosi i test non si sporcano tra loro.
    process(clock_core)
    begin
        if rising_edge(clock_core) then
            restart <= '0';
            if button_levels(2) = '0' then -- Ignora i tasti laterali finche e premuto il reset centrale (BTNC)
                -- Pressione destra senza tenere premuto sinistra (esclude doppia pressione simultanea)
                if button_pressed(0) = '1' and button_levels(1) = '0' then
                    if active_program = prog_sel_t'high then active_program <= prog_sel_t'low;
                    else active_program <= prog_sel_t'succ(active_program); end if;
                    restart <= '1';
                -- Pressione sinistra senza tenere premuto destra
                elsif button_pressed(1) = '1' and button_levels(0) = '0' then
                    if active_program = prog_sel_t'low then active_program <= prog_sel_t'high;
                    else active_program <= prog_sel_t'pred(active_program); end if;
                    restart <= '1';
                end if;
            end if;
        end if;
    end process;

    reset_core    <= restart or button_levels(2); -- Reset attivo per almeno 1 ciclo al cambio test o finche BTNC e premuto
    selected_test <= std_logic_vector(to_unsigned(prog_sel_t'pos(active_program),3));

    -- Monitor di esito su scheda: controlla la store a RESULT_ADDRESS, l'assenza di store errata su Mem[32] in flush_store,
    -- il numero totale di commit e il PC finale (non sostituisce il dump completo dei testbench RTL).
    process(clock_core)
        variable observed : std_logic_vector(31 downto 0);
        variable seen, bad : std_logic;
    begin
        if rising_edge(clock_core) then
            if reset_core = '1' then
                -- Azzera contatori e stato verifica a ogni reset o cambio programma
                result_word <= (others => '0'); result_seen <= '0';
                result_valid <= '0'; test_pass <= '0'; test_error <= '0';
                retired <= 0; run_timer <= 0;
            elsif result_valid = '0' then
                observed := result_word; seen := result_seen; bad := test_error;

                -- Osserva le scritture definitive in RAM al commit
                if mem_we = '1' then
                    if dbg_mem_addr = RESULT_ADDRESS(active_program) then
                        observed := mem_data; seen := '1'; -- Cattura la parola significativa attesa dal programma
                    end if;
                    if active_program = PROG_FLUSH_STORE and dbg_mem_addr = x"00000020" then
                        bad := '1'; -- Sicurezza flush_store: Mem[32] (= 0x20) non deve MAI ricevere una scrittura!
                    end if;
                end if;
                result_word <= observed; result_seen <= seen; test_error <= bad;

                -- Conta i commit ordinati finche non raggiunge l'ultimo commit previsto (COMMIT_COUNT)
                if dbg_commit_ack = '1' then
                    if retired < 127 then retired <= retired+1; end if;
                    if retired = COMMIT_COUNT(active_program)-1 then
                        result_valid <= '1'; -- Fine test raggiunta
                        -- In lsu_deadlock e isa_x0 l'ultima istruzione e una LW di controllo: verifica anche il valore ritirato su RF
                        if active_program = PROG_LSU_DEADLOCK or active_program = PROG_ISA_X0 then
                            if dbg_commit_we /= '1' or dbg_commit_value /= EXPECTED_WORD(active_program) then bad := '1'; end if;
                        end if;
                        -- Dichiara OK solo se dato, PC finale e assenza errori coincidono col golden model
                        if seen = '1' and observed = EXPECTED_WORD(active_program)
                           and dbg_commit_pc = LAST_PC(active_program) and bad = '0' then
                            test_pass <= '1';
                        else
                            test_error <= '1';
                        end if;
                    end if;
                end if;

                -- Watchdog timeout (1 secondo a 50 MHz): evita attese infinite se un bug fermasse il commit
                if run_timer = RUN_TIMEOUT_CYCLES-1 then
                    result_valid <= '1'; test_pass <= '0'; test_error <= '1';
                else
                    run_timer <= run_timer+1;
                end if;
            end if;
        end if;
    end process;

    -- Mappatura LED della ZedBoard:
    -- LD7..LD2: un LED per il test attivo. LD1=OK, LD0=FAIL; i soli LED di esito sono spenti in RUN/reset
    process(all)
        variable lamps : std_logic_vector(7 downto 0);
    begin
        lamps := (others => '0');
        lamps(7-prog_sel_t'pos(active_program)) := '1';
        lamps(1) := result_valid and test_pass and not reset_core;
        lamps(0) := result_valid and not test_pass and not reset_core;
        led <= lamps;
    end process;

    -- Istanza del driver OLED 128x32 per mostrare nome test, GOT, EXP, esito e decimale
    display : entity work.oled_result
        port map (clk          => clock_core,
                  result_data  => result_word,
                  result_valid => result_seen and not reset_core,
                  test_select  => active_program,
                  test_done    => result_valid and not reset_core,
                  test_pass    => test_pass,
                  oled_dc      => oled_dc,   oled_res  => oled_res,
                  oled_sclk    => oled_sclk, oled_sdin => oled_sdin,
                  oled_vbat    => oled_vbat, oled_vdd  => oled_vdd);

    -- Istanza del core Tomasulo classico (senza estensioni) pilotato con il programma selezionato a runtime
    core : entity work.tomasulo_phase6_top
        generic map (PROG_SEL => PROG_SEL)
        port map (
            clk                  => clock_core,
            rst                  => reset_core,
            dbg_pc               => dbg_pc,
            dbg_cdb_valid        => dbg_cdb_valid,
            dbg_cdb_tag          => dbg_cdb_tag,
            dbg_cdb_value        => dbg_cdb_value,
            dbg_cdb_dest         => dbg_cdb_dest,
            dbg_alu_cdb_stall    => dbg_alu_cdb_stall,
            dbg_lsu_cdb_stall    => dbg_lsu_cdb_stall,
            dbg_commit_ack       => dbg_commit_ack,
            dbg_commit_pc        => dbg_commit_pc,
            dbg_commit_we        => dbg_commit_we,
            dbg_commit_tag       => dbg_commit_tag,
            dbg_commit_rd        => dbg_commit_rd,
            dbg_commit_value     => dbg_commit_value,
            dbg_commit_is_branch => dbg_commit_is_branch,
            dbg_mem_we           => mem_we,
            dbg_mem_addr         => dbg_mem_addr,
            dbg_mem_wdata        => mem_data,
            dbg_flush            => dbg_flush,
            dbg_flush_pc         => dbg_flush_pc,
            dbg_issue_we         => dbg_issue_we,
            dbg_issue_pc         => dbg_issue_pc,
            dbg_issue_tag        => dbg_issue_tag,
            dbg_dump             => '0', -- Dump solo per simulazione RTL
            program_select       => active_program
        );
end architecture;
