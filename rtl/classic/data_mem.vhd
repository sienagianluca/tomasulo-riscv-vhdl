-- RAM dati da 32 parole (128 byte): lettura asincrona per le load, scrittura sincrona solo al commit delle store.
-- Questo file implementa la RAM utilizzata da LW e SW

library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;
use work.programs_pkg.all; -- Importa INITIAL_RAM e il tipo rom_t da 32 word

entity data_mem is
    port (
        clk              : in  std_logic;                      -- Clock di sistema
        rst              : in  std_logic;                      -- Reset sincrono: ripristina INITIAL_RAM

        -- Porta di lettura combinatoria usata dalla LSU per servire una LW autorizzata
        mem_raddr        : in  std_logic_vector(31 downto 0);  -- Indirizzo in byte da leggere (multipli di 4, 0..124)
        mem_rdata        : out std_logic_vector(31 downto 0);  -- Parola a 32 bit letta all'istante

        -- Porta di scrittura sincrona pilotata dal ROB al solo Commit (nessuna store speculativa modifica la RAM)
        commit_mem_we    : in  std_logic;                      -- '1' al commit di una SW
        commit_mem_addr  : in  std_logic_vector(31 downto 0);  -- Indirizzo destinazione in byte
        commit_mem_wdata : in  std_logic_vector(31 downto 0);  -- Dato a 32 bit da scrivere in RAM

        dbg_dump         : in  std_logic := '0'                -- Solo simulazione: stampa tutte le 32 parole della RAM
    );
end entity data_mem;

architecture rtl of data_mem is

    subtype ram_t is rom_t;                        -- Array di 32 parole a 32 bit, quindi 1024 bit, ossia 128 byte
    constant INIT_RAM : ram_t := INITIAL_RAM;      -- Snapshot iniziale (es. vettori [2,3] e [5,6])

    signal ram : ram_t := INIT_RAM;                -- Contenuto corrente della memoria dati

begin

    -- Indice di parola dai bit 6..2. L'indirizzo è espresso in byte, mentre l'array ram è organizzato in parole da 4 byte, quindi per ottenere l'indice di parola bisogna dividere per 4
    mem_rdata <= ram(to_integer(unsigned(mem_raddr(6 downto 2)))); -- è un'assegnazione combinatoria 

    -- Processo sincrono: reset e scritture avvengono solo al fronte di clock
    process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                -- Ripristina sempre i dati iniziali al reset
                ram <= INIT_RAM;
            elsif commit_mem_we = '1' then
                -- Scrittura sicura solo al commit: garantisce stato preciso della memoria in caso di branch flush
                ram(to_integer(unsigned(commit_mem_addr(6 downto 2)))) <= commit_mem_wdata;
            end if;

            -- Controlli di validita e dump di verifica attivi solo in simulazione RTL
            -- synthesis translate_off
            if commit_mem_we = '1' and rst = '0' then
                -- Verifica che l'indirizzo resti dentro i 128 byte e sia allineato a word (ultimi 2 bit = "00")
                assert unsigned(commit_mem_addr) < 128 and commit_mem_addr(1 downto 0) = "00"
                    report "Store fuori RAM o non allineata" severity failure;
            end if;
            if dbg_dump = '1' then
                report "[DUMP RAM BEGIN]";
                for i in 0 to 31 loop
                assert not is_x(ram(i)) report "Valore sconosciuto nel dump" severity failure; -- Nessun valore indefinito ammesso
                    report "[HW DUMP MEM] addr=" & integer'image(i * 4) & " val=" &
                        integer'image(to_integer(signed(ram(i)))); -- Stampa indirizzo byte e contenuto signed
                end loop;
                report "[DUMP RAM END]";
            end if;
            -- synthesis translate_on
        end if;
    end process;
end architecture rtl;
