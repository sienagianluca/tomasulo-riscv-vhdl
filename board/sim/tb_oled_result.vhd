library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.env.all;
use work.tomasulo_pkg.all;

-- Testbench autonomo per il driver OLED SSD1306 (oled_result):
-- 1) Verifica il rispetto rigoroso dei tempi di sequenza alimentazione/reset (VDD -> RES -> VBAT -> Display ON).
-- 2) Simula un ricevitore SPI Modo 0 ricostruendo l'intera memoria GRAM 128x32 (512 byte) inviata su MOSI.
-- 3) Controlla colonne significative dei glifi per 28, 27, -14, 343, FAIL e "--------"/"RUN".
entity tb_oled_result is
    -- Velocizza la simulazione: SCLK ogni 4 cicli (anziche 100) e ritardi ms scalati di 1000x
    generic (SPI_HALF_CYCLES : positive := 2; DELAY_SCALE : positive := 1000);
end;

architecture sim of tb_oled_result is
    signal clk      : std_logic := '0';                     -- Clock a 50 MHz (periodo 20 ns)
    signal data     : std_logic_vector(31 downto 0) := x"0000001C"; -- Primo valore simulato: 28 (0x1C)
    signal valid    : std_logic := '1';                     -- Risultato valido iniziale
    signal selected : prog_sel_t := PROG_DOT_PRODUCT;       -- Primo programma visualizzato
    signal done, passed : std_logic := '1';                 -- Test completato con successo ("OK")
    signal dc, res_n, sclk, sdin, vbat_n, vdd_n : std_logic;-- Uscite fisiche del driver OLED sotto test
    signal frames     : natural := 0;                       -- Contatore frame completi (da 512 byte) ricevuti
    signal display_on : std_logic := '0';                   -- Si alza quando il ricevitore riceve il comando 0xAF

    type ram_t is array(0 to 511) of std_logic_vector(7 downto 0);       -- Copia locale della GRAM 4 pagine x 128 col
    type bytes_t is array(natural range <>) of std_logic_vector(7 downto 0);
    -- Sequenza esatta dei 13 comandi iniziali attesi: AE (Display OFF) + i 12 byte di INIT
    constant EXPECTED_INIT : bytes_t := (x"AE", x"8D", x"14", x"D9", x"F1",
        x"81", x"0F", x"A0", x"C0", x"DA", x"00", x"20", x"02");
begin
    clk <= not clk after 10 ns; -- 50 MHz esatti come clock_core su ZedBoard

    dut : entity work.oled_result
        generic map (SPI_HALF_CYCLES => SPI_HALF_CYCLES, DELAY_SCALE => DELAY_SCALE)
        port map (clk => clk, result_data => data, result_valid => valid,
                  test_select => selected, test_done => done, test_pass => passed,
                  oled_dc => dc, oled_res => res_n, oled_sclk => sclk,
                  oled_sdin => sdin, oled_vbat => vbat_n, oled_vdd => vdd_n);

    -- Verifica in simulazione le attese minime di power-on, ridotte tramite DELAY_SCALE
    power_check : process
        variable logic_on, panel_on, reset_start : time;
    begin
        wait until vdd_n = '0'; logic_on := now;
        wait until res_n = '0';
        assert now-logic_on >= 1 ms / DELAY_SCALE report "Attesa VDD troppo breve" severity failure;
        reset_start := now;
        wait until res_n = '1';
        assert now-reset_start >= 1 ms / DELAY_SCALE report "Reset OLED troppo breve" severity failure;
        wait until vbat_n = '0'; panel_on := now;
        wait until display_on = '1';
        assert now-panel_on >= 100 ms / DELAY_SCALE report "Attesa VBAT troppo breve" severity failure;
        wait;
    end process;

    -- Modello del controller SSD1306: campiona i bit SPI sul fronte di salita di SCLK e verifica ogni frame
    receiver : process
        variable b           : std_logic_vector(7 downto 0);
        variable is_data     : std_logic;
        variable init_pos    : natural := 0;
        variable page, col   : natural := 0;
        variable pixel_count : natural := 0;
        variable ram         : ram_t := (others => x"FF");
    begin
        loop
            -- Deserializza 8 bit (MSB per primo) controllando stabilita alimentazione e segnale D/C#
            for bit_no in 7 downto 0 loop
                wait until rising_edge(sclk);
                assert vdd_n = '0' and res_n = '1'
                    report "SPI senza VDD o durante reset" severity failure;
                if bit_no = 7 then is_data := dc; -- Memorizza il valore di DC al primo bit del byte
                else assert dc = is_data report "DC cambia dentro un byte" severity failure;
                end if;
                b(bit_no) := sdin;
            end loop;

            if init_pos < EXPECTED_INIT'length then
                -- Fase 1: verifica uno ad uno i 13 comandi di inizializzazione SSD1306
                assert is_data = '0' and b = EXPECTED_INIT(init_pos)
                    report "Comando di inizializzazione errato" severity failure;
                init_pos := init_pos+1;
            elsif is_data = '0' then
                -- Fase 2: decodifica comandi operativi (Display ON 0xAF, Page Set 0xB0..0xB3, Colonna 0x00/0x10)
                if b = x"AF" then
                    assert frames = 1 report "Display acceso prima di scrivere tutto" severity failure;
                    display_on <= '1';
                elsif b(7 downto 4) = x"B" then page := to_integer(unsigned(b(1 downto 0)));
                elsif b = x"00" then col := 0;
                else assert b = x"10" report "Comando pagina inatteso" severity failure;
                end if;
            else
                -- Fase 3: scrive il byte di pixel nella GRAM simulata (4 pagine * 128 colonne = 512 byte)
                assert vbat_n = '0' report "Pixel senza alimentazione pannello" severity failure;
                ram(page*128+col) := b;
                if col < 127 then col := col+1; end if;
                pixel_count := pixel_count+1;
                if pixel_count = 512 then
                    -- Frame completato: controlla colonne chiave della GRAM (ogni carattere e largo 8 pixel)
                    if frames = 0 then
                        assert ram(0) = x"00" and ram(2*8) = x"7F" report "Atteso 1 DOT PRODUCT" severity failure;
                        assert ram(128+10*8) = x"00" and ram(128+11*8) = x"3E" report "GOT hex 1C errato" severity failure;
                        assert ram(256+11*8) = x"3E" report "EXP hex 1C errato" severity failure;
                        assert ram(384) = x"3E" and ram(384+8) = x"7F" report "Atteso OK" severity failure;
                    elsif frames = 1 then
                        assert ram(0) = x"42" and ram(2*8) = x"7F" report "Atteso 2 DEPENDENCIES" severity failure;
                        assert ram(128+11*8) = x"7F" and ram(256+11*8) = x"7F" report "Atteso hex 1B" severity failure;
                    elsif frames = 2 then
                        -- Verifica numero negativo: hex FFFFFFF2 e conversione decimale con segno -014
                        assert ram(0) = x"27" report "Atteso 5 ISA X0" severity failure;
                        assert ram(128+4*8) = x"7F" and ram(128+10*8) = x"7F" and ram(128+11*8) = x"42"
                            report "Atteso FFFFFFF2" severity failure;
                        assert ram(384+9*8) = x"08" and ram(384+11*8) = x"00" and ram(384+12*8) = x"18"
                            report "Atteso decimale -014" severity failure;
                    elsif frames = 3 then
                        -- Verifica numero positivo > 255: hex 00000157 e decimale 343
                        assert ram(0) = x"18" report "Atteso 4 FLUSH STORE" severity failure;
                        assert ram(128+9*8) = x"00" and ram(128+10*8) = x"27" and ram(128+11*8) = x"01"
                            report "Atteso hex 157" severity failure;
                        assert ram(384+10*8) = x"21" and ram(384+11*8) = x"18" and ram(384+12*8) = x"21"
                            report "Atteso decimale 343" severity failure;
                    elsif frames = 4 then
                        -- Verifica visualizzazione stato FAIL
                        assert ram(384) = x"7F" report "Atteso FAIL" severity failure;
                    else
                        -- Verifica azzeramento dopo reset: trattini "--------" al posto di GOT e stato "RUN"
                        assert ram(128+4*8) = x"08" report "Attesi trattini in assenza di risultato" severity failure;
                        assert ram(384) = x"7F" and ram(384+8) = x"3F" report "Atteso RUN" severity failure;
                    end if;
                    pixel_count := 0; frames <= frames+1;
                end if;
            end if;
        end loop;
    end process;

    -- Sequenza di stimoli che cambia programma/risultato ad ogni nuovo frame refresh
    stimulus : process
    begin
        wait until display_on = '1';
        data <= x"0000001B"; selected <= PROG_DEP_TEST;
        wait until frames = 2;
        data <= x"FFFFFFF2"; selected <= PROG_ISA_X0;
        wait until frames = 3;
        data <= x"00000157"; selected <= PROG_FLUSH_STORE;
        wait until frames = 4;
        passed <= '0';          -- Simula fallimento test ("FAIL")
        wait until frames = 5;
        valid <= '0'; done <= '0'; -- Simula reset/esecuzione in corso ("--------" / "RUN")
        wait until frames = 6;
        report "[OLED TEST PASS] menu, GOT/EXP hex32, signed decimal, OK/FAIL/RUN, SPI power";
        finish;
    end process;

    -- Watchdog anti-blocco per la simulazione del driver SPI
    watchdog : process
    begin
        wait for 2 sec;
        assert false report "Timeout OLED" severity failure;
    end process;
end architecture;
