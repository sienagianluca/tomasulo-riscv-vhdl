library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.env.all;
use work.tomasulo_pkg.all;

-- Testbench integrato del sistema ZedBoard (zedboard_top con core + pulsanti + monitor LED):
-- verifica in simulazione RTL i 6 benchmark nella stessa istanza e i cambi test
-- con wrap-around (BTNR/BTNL), debounce, hold prolungato, doppia pressione, reset (BTNC) e watchdog.
entity tb_zedboard is end;

architecture sim of tb_zedboard is
    -- Pattern LED attesi quando il test 1..6 termina con OK: LD7..LD2 = test attivo, LD1 = 1 (OK)
    type led_patterns_t is array(0 to 5) of std_logic_vector(7 downto 0);
    constant EXPECTED_OK : led_patterns_t := (x"82", x"42", x"22", x"12", x"0A", x"06");

    signal clk         : std_logic := '0';                     -- Oscillatore PL a 100 MHz (periodo 10 ns -> clock_core 50 MHz)
    signal c, l, r     : std_logic := '0';                     -- Ingressi pulsanti centro (reset), sinistra e destra
    signal led         : std_logic_vector(7 downto 0);         -- LED della istanza principale
    signal timeout_led : std_logic_vector(7 downto 0);         -- LED della seconda istanza configurata con timeout brevissimo
begin
    clk <= not clk after 5 ns; -- 100 MHz in ingresso al wrapper ZedBoard

    -- Istanza principale con finestra antirimbalzo ridotta a 4 cicli per accelerare la simulazione
    dut : entity work.zedboard_top
        generic map (DEBOUNCE_CYCLES => 4, RUN_TIMEOUT_CYCLES => 500)
        port map (clk_100 => clk, btn_c => c, btn_l => l, btn_r => r, led => led,
                  oled_dc => open, oled_res => open, oled_sclk => open,
                  oled_sdin => open, oled_vbat => open, oled_vdd => open);

    -- Seconda istanza dedicata al test del watchdog: RUN_TIMEOUT_CYCLES=4 forza FAIL (LD7+LD0 = 0x81)
    watchdog_dut : entity work.zedboard_top
        generic map (DEBOUNCE_CYCLES => 4, RUN_TIMEOUT_CYCLES => 4)
        port map (clk_100 => clk, btn_c => '0', btn_l => '0', btn_r => '0', led => timeout_led,
                  oled_dc => open, oled_res => open, oled_sclk => open,
                  oled_sdin => open, oled_vbat => open, oled_vdd => open);

    stimulus : process
        -- Procedura helper: verifica che i LED mostrino il programma n terminato con OK
        procedure check_test(n : natural) is
        begin
            assert led = EXPECTED_OK(n)
                report "Selezione o risultato errato nel test " & integer'image(n) severity failure;
            report "[MENU TEST PASS] test=" & integer'image(n);
        end;

        -- Procedura helper: simula una pressione reale con margine asincrono (3 ns), hold (1 us) e attesa esecuzione (8 us)
        procedure press(signal key : out std_logic) is
        begin
            wait for 3 ns; key <= '1'; wait for 1 us;
            key <= '0'; wait for 8 us;
        end;
    begin
        -- 1) Verifica avvio: a reset appena partito deve accendersi solo LD7 (0x80 = test 1 in RUN)
        wait for 100 ns;
        assert led = x"80" report "LED di avvio errati: atteso solo LD7" severity failure;

        -- 2) Attende fine dot_product (LD7+LD1=0x82) e controlla che watchdog_dut abbia segnalato errore (0x81)
        wait for 7900 ns; check_test(0);
        assert timeout_led = x"81" report "Timeout non segnalato" severity failure;

        -- 3) Test antirimbalzo (glitch): impulso da 25 ns (< 4 cicli a 50 MHz = 80 ns) deve essere ignorato
        r <= '1'; wait for 25 ns; r <= '0'; wait for 1 us; check_test(0);

        -- 4) Scorrimento in avanti con BTNR attraverso tutti i 6 programmi e wrap-around da stress (5) a dot_product (0)
        for n in 1 to 6 loop press(r); check_test(n mod 6); end loop;

        -- 5) Pressione lunga su BTNL dal primo test: deve fare wrap-around allo stress (5) una sola volta (no autorepeat)
        l <= '1'; wait for 20 us; check_test(5);
        l <= '0'; wait for 1 us;

        -- 6) Test pulsante centrale BTNC: mantiene il test 6 e, dopo il debounce, spegne LD1 (0x04); al rilascio riesegue il test
        c <= '1'; wait for 1 us;
        assert led = x"04" report "Reset non pulisce l'esito" severity failure;
        c <= '0'; wait for 8 us; check_test(5);

        -- 7) Doppia pressione simultanea BTNL + BTNR: deve essere ignorata senza cambiare programma
        l <= '1'; r <= '1'; wait for 2 us; check_test(5);
        l <= '0'; r <= '0'; wait for 1 us;

        -- 8) Scorrimento a ritroso fino al primo test (dot_product dopo dep_test, che aveva scritto Mem[0]):
        -- dimostra che ogni cambio test resetta correttamente anche RAM e Register File (risultato sempre 28).
        for n in 4 downto 0 loop press(l); check_test(n); end loop;

        report "[BOARD TEST PASS] sei ROM, wrap, reset, debounce, hold, dual press, watchdog";
        finish;
    end process;
end;
