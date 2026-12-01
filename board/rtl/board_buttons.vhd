library ieee;
use ieee.std_logic_1164.all;

-- Antirimbalzo (debounce) e sincronizzazione per 3 pulsanti fisici attivi alti (BTNC, BTNL, BTNR).
-- Richiede che il livello resti stabile per STABLE_CYCLES (= 10 ms a 50 MHz) prima di accettarlo.
-- Un pulsante tenuto premuto genera UN solo impulso su 'pressed' (nessuna autoripetizione continua).
entity board_buttons is
    generic (STABLE_CYCLES : positive := 500_000); -- 500.000 cicli a 50 MHz = 10 ms di finestra antirimbalzo
    port (clk     : in std_logic;                      -- Clock del core (50 MHz)
          buttons : in std_logic_vector(2 downto 0);  -- Ingressi asincroni dai pin: (2)=centro, (1)=sinistra, (0)=destra
          -- levels = livello pulito e stabile (es. reset continuo); pressed = impulso lungo 1 ciclo sul fronte 0->1
          levels, pressed : out std_logic_vector(2 downto 0));
end;

architecture rtl of board_buttons is
    -- Due FF in cascata riducono la probabilita di propagare metastabilita dagli ingressi asincroni
    signal sync_a, sync_b : std_logic_vector(2 downto 0) := (others => '0');
    signal stable : std_logic_vector(2 downto 0) := (others => '0'); -- Stato stabile riconosciuto per ciascun tasto
    type counts_t is array(0 to 2) of natural range 0 to STABLE_CYCLES-1;
    signal count : counts_t := (others => 0);                        -- Contatore indipendente di stabilita per tasto

    -- ASYNC_REG identifica i FF sincronizzatori e ne favorisce il piazzamento vicino
    attribute ASYNC_REG : string;
    attribute ASYNC_REG of sync_a, sync_b : signal is "TRUE";
begin
    levels <= stable; -- Espone continuamente il livello gia filtrato

    process(clk)
    begin
        if rising_edge(clk) then
            sync_a <= buttons; sync_b <= sync_a; -- Campionamento a 2 flip-flop nel dominio clock_core
            pressed <= (others => '0');          -- L'impulso 'pressed' dura esattamente un solo ciclo di clock

            for i in 0 to 2 loop
                if sync_b(i) = stable(i) then
                    count(i) <= 0;               -- Segnale uguale allo stato attuale: nessun cambio in corso, azzera timer
                elsif count(i) = STABLE_CYCLES-1 then
                    stable(i) <= sync_b(i);      -- Rimasto diverso per tutti i 10 ms: accetta il nuovo stato (0->1 o 1->0)
                    count(i) <= 0;
                    pressed(i) <= sync_b(i);     -- Emette impulso '1' solo alla pressione (quando sync_b='1'), non al rilascio!
                else
                    count(i) <= count(i)+1;      -- Segnale diverso ma non ancora stabile: incrementa il filtro
                end if;
            end loop;
        end if;
    end process;
end;
