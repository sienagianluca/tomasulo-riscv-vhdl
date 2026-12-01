library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.tomasulo_pkg.all;
use work.board_tests_pkg.all;

-- Driver per il display OLED 128x32 della ZedBoard (controller SSD1306 via SPI modo 0, MSB prima).
-- Non usa framebuffer RAM: genera al volo le 4 pagine (righe) di testo da 16 caratteri (celle 5x7 + 3 spazi).
-- Nota hardware: i pin di alimentazione oled_vdd e oled_vbat sono ATTIVI BASSI ('0' = acceso).
-- Riferimento sequenza di accensione: github.com/Digilent/Zedboard-OLED (OLEDCtrl).
entity oled_result is
    generic (
        CLOCK_HZ        : positive := 50_000_000; -- Frequenza di clock in ingresso (50 MHz)
        SPI_HALF_CYCLES : positive := 50;         -- Semiperiodo SPI = 50 cicli -> SCLK = 500 kHz
        -- Fattore di scala solo per velocizzare i testbench (in simulazione 1000; su FPGA sempre 1!)
        DELAY_SCALE     : positive := 1
    );
    port (
        clk          : in std_logic;                     -- Clock di sistema (50 MHz)
        result_data  : in std_logic_vector(31 downto 0); -- Valore a 32 bit catturato dal test
        result_valid : in std_logic;                     -- '1' se il dato osservato e valido (altrimenti mostra "--------")
        test_select  : in prog_sel_t;                    -- Test attualmente selezionato (1..6)
        test_done, test_pass : in std_logic;             -- test_done='1' a test concluso ("RUN" se '0'); test_pass='1'->"OK", '0'->"FAIL"
        -- Pin fisici SPI e alimentazione verso il pannello OLED della ZedBoard
        oled_dc, oled_res, oled_sclk, oled_sdin : out std_logic;
        oled_vbat, oled_vdd : out std_logic
    );
end entity;

architecture rtl of oled_result is
    -- Impedisce periodi nulli quando DELAY_SCALE in testbench e molto grande
    function at_least_one(n : natural) return positive is
    begin
        if n = 0 then return 1; else return n; end if;
    end;

    constant ONE_MS       : positive := at_least_one(CLOCK_HZ / 1000 / DELAY_SCALE); -- 1 ms per sequenza reset/VDD
    constant PANEL_WAIT   : positive := 100 * ONE_MS; -- Attesa di 100 ms dopo l'abilitazione VBAT (con DELAY_SCALE=1)
    constant REFRESH_WAIT : positive := 200 * ONE_MS; -- Pausa di 200 ms fra frame, oltre al tempo di trasmissione SPI

    type bytes_t is array (natural range <>) of std_logic_vector(7 downto 0);
    -- Sequenza comandi di inizializzazione SSD1306:
    -- charge pump (8D 14), precharge (D9 F1), contrast (81 0F), orientamento (A0 C0), pin COM (DA 00), page mode (20 02).
    constant INIT : bytes_t := (x"8D", x"14", x"D9", x"F1", x"81", x"0F",
                               x"A0", x"C0", x"DA", x"00", x"20", x"02");

    -- Stati della FSM principale di inizializzazione + refresh ciclico del display
    type state_t is (power_logic, display_off, reset_low, reset_high,
                     init_send, panel_power, page_command, pixels,
                     display_on, frame_wait, decimal_start, decimal_step, send_byte, wait_byte);

    signal state         : state_t := power_logic;  -- Stato corrente FSM display
    signal after_send    : state_t := display_off;  -- Stato di ritorno dopo che send_byte ha spedito un byte SPI
    signal delay_count   : natural range 0 to REFRESH_WAIT := 0; -- Contatore di cicli per reset, VBAT e pausa fra frame
    signal init_index    : natural range 0 to INIT'length-1 := 0; -- Indice nella sequenza INIT
    signal page          : natural range 0 to 3 := 0;             -- Riga corrente (0..3 pagine alte 8 pixel)
    signal column        : natural range 0 to 127 := 0;           -- Colonna X corrente (0..127)
    signal command_index : natural range 0 to 2 := 0;             -- Sotto-passo per inviare i 3 byte di indirizzo pagina
    signal first_frame   : boolean := true;                       -- Al primo frame accende il display solo dopo averlo riempito

    -- Snapshot stabile dei dati bloccati a inizio frame (evita sfarfallii a meta aggiornamento)
    signal frame_data    : std_logic_vector(31 downto 0) := (others => '0');
    signal frame_valid   : std_logic := '0';
    signal frame_test    : prog_sel_t := PROG_DOT_PRODUCT;
    signal frame_done, frame_pass : std_logic := '0';

    -- Registri dell'algoritmo iterativo Double-Dabble (binario -> 3 cifre BCD per numeri in -999..999)
    signal decimal_digits    : unsigned(11 downto 0) := (others => '0'); -- 3 nibble BCD (centinaia, decine, unita)
    signal decimal_shift     : unsigned(9 downto 0) := (others => '0');  -- Valore assoluto a 10 bit da shiftare
    signal decimal_negative, decimal_available : boolean := false;        -- Segno '-' e flag di intervallo -999..999
    signal decimal_count     : natural range 0 to 9 := 0;                 -- 10 iterazioni (una per bit di decimal_shift)

    -- Segnali del trasmettitore SPI a 8 bit
    signal tx_data      : std_logic_vector(7 downto 0) := (others => '0'); -- Byte da trasmettere
    signal tx_start     : std_logic := '0';                                -- Impulso di avvio trasmissione SPI
    signal tx_done      : std_logic := '0';                                -- Impulso di fine byte SPI
    signal tx_busy      : std_logic := '0';                                -- '1' mentre SCLK sta scandendo gli 8 bit
    signal spi_count    : natural range 0 to SPI_HALF_CYCLES-1 := 0;       -- Divisore di frequenza per generare SCLK
    signal bit_index    : natural range 0 to 7 := 7;                       -- Contatore bit corrente (7 down to 0)
    signal shift_data   : std_logic_vector(7 downto 0) := (others => '0'); -- Registro a scorrimento TX
    signal serial_clock : std_logic := '0';                                -- Linea SCLK interna (riposa a '0')
    signal serial_data  : std_logic := '0';                                -- Linea MOSI (oled_sdin)
    signal dc           : std_logic := '0';                                -- Data/Command ('0'=comando, '1'=pixel RAM)
    signal res_n        : std_logic := '1';                                -- Reset OLED attivo basso
    signal vdd_n        : std_logic := '1';                                -- Alimentazione logica OLED (attiva bassa)
    signal vbat_n       : std_logic := '1';                                -- Alimentazione pannello (attiva bassa)

    -- Font 5x7 minimo: per ogni carattere restituisce 1 colonna verticale di 8 bit (bit 0 in alto).
    -- Le colonne x = 5, 6, 7 restano vuote per formare la spaziatura della cella larga 8 pixel.
    function glyph(c : character; x : natural) return std_logic_vector is
        variable g : std_logic_vector(39 downto 0); -- 5 colonne * 8 bit = 40 bit
    begin
        case c is
            when '0' => g := x"3E5149453E";
            when '1' => g := x"00427F4000";
            when '2' => g := x"4261514946";
            when '3' => g := x"2141454B31";
            when '4' => g := x"1814127F10";
            when '5' => g := x"2745454539";
            when '6' => g := x"3C4A494930";
            when '7' => g := x"0101710907";
            when '8' => g := x"3649494936";
            when '9' => g := x"064949291E";
            when 'A' => g := x"7E1111117E";
            when 'B' => g := x"7F49494936";
            when 'C' => g := x"3E41414122";
            when 'D' => g := x"7F4141221C";
            when 'E' => g := x"7F49494941";
            when 'F' => g := x"7F09090901";
            when 'G' => g := x"3E41495132";
            when 'K' => g := x"7F08142241";
            when 'N' => g := x"7F0408107F";
            when 'P' => g := x"7F09090906";
            when 'V' => g := x"1F2040201F";
            when '-' => g := x"0808080808";
            when 'H' => g := x"7F0808087F";
            when 'I' => g := x"00417F4100";
            when 'L' => g := x"7F40404040";
            when 'M' => g := x"7F020C027F";
            when 'O' => g := x"3E4141413E";
            when 'R' => g := x"7F09192946";
            when 'S' => g := x"4649494931";
            when 'T' => g := x"01017F0101";
            when 'U' => g := x"3F4040403F";
            when 'W' => g := x"3F4038403F";
            when 'X' => g := x"6314081463";
            when 'x' => g := x"4428102844";
            when ':' => g := x"0036360000";
            when others => g := (others => '0'); -- Spazio vuoto per qualunque altro carattere
        end case;
        if x >= 5 then return x"00"; end if; -- 3 colonne di margine tra un carattere e il successivo
        return g(39-x*8 downto 32-x*8);
    end;

    -- Costruisce al volo la stringa a 16 caratteri della riga p (0..3) ed estrae la colonna di pixel col (0..127)
    function pixel_byte(p, col : natural; value : std_logic_vector(31 downto 0);
                        valid : std_logic; selected : prog_sel_t;
                        done, passed : std_logic; digits : unsigned(11 downto 0);
                        negative, available : boolean) return std_logic_vector is
        constant hex_digits : string := "0123456789ABCDEF";
        variable line_text : string(1 to 16) := (others => ' ');
        variable pos : natural := col / 8; -- Indice carattere nella riga (0..15)
        variable word : std_logic_vector(31 downto 0);
    begin
        case p is
            when 0 =>
                line_text := TEST_NAMES(selected); -- Riga 0: nome del test attivo
            when 1 | 2 =>
                -- Riga 1: "GOT <8 hex>" (dato letto dal core); Riga 2: "EXP <8 hex>" (valore atteso)
                if p = 1 then line_text(1 to 4) := "GOT "; word := value;
                else line_text(1 to 4) := "EXP "; word := EXPECTED_WORD(selected); end if;
                for i in 0 to 7 loop
                    if p = 1 and valid = '0' then line_text(5+i) := '-'; -- Mostra trattini prima che la SW venga vista
                    else line_text(5+i) := hex_digits(to_integer(unsigned(word(31-i*4 downto 28-i*4)))+1);
                    end if;
                end loop;
            when others =>
                -- Riga 3: stato finale RUN / OK / FAIL e valore decimale con segno se nel range -999..999
                if done = '0' then line_text(1 to 3) := "RUN";
                elsif passed = '1' then line_text(1 to 2) := "OK";
                else line_text(1 to 4) := "FAIL"; end if;
                -- I risultati dei sei test sono tra -14 e 343; valori fuori range restano solo in HEX senza troncamenti.
                if valid = '1' and available then
                    line_text(6 to 9) := "DEC ";
                    if negative then line_text(10) := '-'; end if;
                    line_text(11) := character'val(character'pos('0')+to_integer(digits(11 downto 8))); -- Centinaia
                    line_text(12) := character'val(character'pos('0')+to_integer(digits(7 downto 4)));  -- Decine
                    line_text(13) := character'val(character'pos('0')+to_integer(digits(3 downto 0)));  -- Unita
                end if;
        end case;
        return glyph(line_text(pos+1), col mod 8);
    end;

begin
    -- Uscite fisiche verso l'OLED integrato della ZedBoard
    oled_sclk <= serial_clock;
    oled_sdin <= serial_data;
    oled_dc   <= dc;   oled_res  <= res_n;
    oled_vdd  <= vdd_n; oled_vbat <= vbat_n;

    -- Trasmettitore SPI Modo 0 a 8 bit: cambia MOSI sul fronte di discesa di SCLK, OLED campiona in salita; SCLK riposa a 0.
    process(clk)
    begin
        if rising_edge(clk) then
            tx_done <= '0';
            if tx_busy = '0' then
                if tx_start = '1' then
                    shift_data <= tx_data; serial_data <= tx_data(7); -- Carica byte e presenta subito il bit MSB
                    bit_index <= 7; spi_count <= 0; tx_busy <= '1';
                end if;
            elsif spi_count = SPI_HALF_CYCLES-1 then
                spi_count <= 0;
                if serial_clock = '0' then
                    serial_clock <= '1'; -- Fronte di salita SCLK: il display legge il bit corrente
                else
                    serial_clock <= '0'; -- Fronte di discesa SCLK: prepara il bit successivo o conclude il byte
                    if bit_index = 0 then
                        tx_busy <= '0'; tx_done <= '1';
                    else
                        bit_index <= bit_index-1;
                        serial_data <= shift_data(bit_index-1);
                    end if;
                end if;
            else
                spi_count <= spi_count+1;
            end if;
        end if;
    end process;

    -- FSM: inizializza il pannello al power-on, poi alterna l'invio del frame a una pausa di 200 ms.
    -- Il pulsante di reset resetta il processore, non toglie mai alimentazione al pannello OLED.
    process(clk)
        variable corrected : unsigned(11 downto 0);
    begin
        if rising_edge(clk) then
            tx_start <= '0';
            case state is
                when power_logic =>
                    vdd_n <= '0'; -- 1) Accende VDD (logica SSD1306) e attende 1 ms
                    if delay_count = ONE_MS then
                        delay_count <= 0; state <= display_off;
                    else delay_count <= delay_count+1; end if;

                when display_off =>
                    dc <= '0'; tx_data <= x"AE"; -- 2) Invia comando Display OFF prima del reset
                    after_send <= reset_low; state <= send_byte;

                when reset_low =>
                    res_n <= '0'; -- 3) Impulso di reset attivo basso per 1 ms
                    if delay_count = ONE_MS then
                        res_n <= '1'; delay_count <= 0; state <= reset_high;
                    else delay_count <= delay_count+1; end if;

                when reset_high =>
                    if delay_count = ONE_MS then -- Attesa post-reset prima dei comandi INIT
                        delay_count <= 0; state <= init_send;
                    else delay_count <= delay_count+1; end if;

                when init_send =>
                    tx_data <= INIT(init_index); dc <= '0'; state <= send_byte; -- 4) Invia i 12 byte di configurazione SSD1306
                    if init_index = INIT'length-1 then after_send <= panel_power;
                    else init_index <= init_index+1; after_send <= init_send; end if;

                when panel_power =>
                    vbat_n <= '0'; -- 5) Accende VBAT (alta tensione pixel) e attende 100 ms prima di disegnare
                    if delay_count = PANEL_WAIT then
                        delay_count <= 0; frame_data <= result_data;
                        frame_valid <= result_valid; frame_test <= test_select;
                        frame_done <= test_done; frame_pass <= test_pass; state <= decimal_start;
                    else delay_count <= delay_count+1; end if;

                -- Conversione binario -> BCD in 10 passi add-3/shift (Double-Dabble): evita divisori costosi sul datapath
                when decimal_start =>
                    decimal_digits <= (others => '0'); decimal_count <= 0;
                    decimal_negative <= signed(frame_data) < 0;
                    decimal_available <= signed(frame_data) >= -999 and signed(frame_data) <= 999;
                    if signed(frame_data) >= -999 and signed(frame_data) <= 999 then
                        decimal_shift <= to_unsigned(abs(to_integer(signed(frame_data(10 downto 0)))),10); -- Valore assoluto a 10 bit
                    else decimal_shift <= (others => '0'); end if;
                    state <= decimal_step;

                when decimal_step =>
                    corrected := decimal_digits;
                    for i in 0 to 2 loop
                        if corrected(i*4+3 downto i*4) >= 5 then -- Regola add-3 del Double-Dabble per il carry decimale
                            corrected(i*4+3 downto i*4) := corrected(i*4+3 downto i*4)+3;
                        end if;
                    end loop;
                    decimal_digits <= corrected(10 downto 0) & decimal_shift(9); -- Shift a sinistra di 1 bit
                    decimal_shift  <= decimal_shift(8 downto 0) & '0';
                    if decimal_count = 9 then state <= page_command;
                    else decimal_count <= decimal_count+1; end if;

                when page_command =>
                    -- Imposta pagina (0xB0+page) e colonna iniziale 0x00 (0x00 basso, 0x10 alto) prima di inviare i 128 byte
                    dc <= '0'; state <= send_byte;
                    case command_index is
                        when 0 => tx_data <= std_logic_vector(to_unsigned(16#B0#+page,8));
                        when 1 => tx_data <= x"00";
                        when 2 => tx_data <= x"10";
                    end case;
                    if command_index = 2 then
                        command_index <= 0; after_send <= pixels;
                    else command_index <= command_index+1; after_send <= page_command;
                    end if;

                when pixels =>
                    -- Trasmette tutti i 128 byte di pixel per ciascuna delle 4 righe/pagine (totale 512 byte per frame)
                    dc <= '1'; tx_data <= pixel_byte(page,column,frame_data,frame_valid,frame_test,frame_done,frame_pass,
                                                   decimal_digits,decimal_negative,decimal_available);
                    state <= send_byte; after_send <= pixels;
                    if column = 127 then
                        column <= 0;
                        if page = 3 then
                            page <= 0;
                            if first_frame then after_send <= display_on;
                            else after_send <= frame_wait; end if;
                        else page <= page+1; after_send <= page_command; end if;
                    else column <= column+1; end if;

                when display_on =>
                    -- Accende lo schermo (0xAF) solo dopo aver riempito tutta la GRAM: evita pixel sporchi all'avvio
                    dc <= '0'; tx_data <= x"AF"; first_frame <= false;
                    after_send <= frame_wait; state <= send_byte;

                when frame_wait =>
                    -- Attende 200 ms, poi campiona una nuova fotografia coerente dei segnali di stato per il prossimo frame
                    if delay_count = REFRESH_WAIT then
                        delay_count <= 0; frame_data <= result_data;
                        frame_valid <= result_valid; frame_test <= test_select;
                        frame_done <= test_done; frame_pass <= test_pass; state <= decimal_start;
                    else delay_count <= delay_count+1; end if;

                -- Sotto-routine di invio singolo byte via trasmettitore SPI
                when send_byte => tx_start <= '1'; state <= wait_byte;
                when wait_byte => if tx_done = '1' then state <= after_send; end if;
            end case;
        end if;
    end process;
end architecture;
