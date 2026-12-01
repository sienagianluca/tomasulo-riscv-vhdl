-- Arbitro combinatorio del Common Data Bus (CDB) con priorita fissa: MUL > LSU > ALU. Si limita a collegare al bus uno dei canali disponibili, seguendo la priorità stabilita.
-- Nota: la MUL non è stallabile perche ha pipeline continua, quindi ha la precedenza assoluta; ALU e LSU congelano il proprio risultato di uscita se ricevono il segnale di stallo.

library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;
use work.tomasulo_pkg.all;

entity cdb_arbiter is
    port (
        -- Canale proveniente dalla ALU (operazioni aritmetiche e BEQ)
        alu_done      : in  std_logic;                          -- '1' quando la ALU ha un risultato pronto
        alu_tag       : in  std_logic_vector(TAG_BITS-1 downto 0); -- Tag ROB dell'istruzione ALU
        alu_value     : in  std_logic_vector(31 downto 0);      -- Risultato ALU (o esito 1/0 per BEQ)
        alu_dest      : in  std_logic_vector(4 downto 0);       -- Registro destinazione (solo per debug)

        -- Canale proveniente dalla MUL (priorita massima)
        mul_done      : in  std_logic;                          -- '1' quando un prodotto esce dallo stadio finale della MUL
        mul_tag       : in  std_logic_vector(TAG_BITS-1 downto 0); -- Tag ROB della MUL
        mul_value     : in  std_logic_vector(31 downto 0);      -- Prodotto a 32 bit bassi
        mul_dest      : in  std_logic_vector(4 downto 0);       -- Registro destinazione (solo per debug)

        -- Canale proveniente dalla LSU (LW completate o indirizzi/dati di SW pronte)
        lsu_done      : in  std_logic;                          -- '1' quando la LSU ha un completamento pronto
        lsu_tag       : in  std_logic_vector(TAG_BITS-1 downto 0); -- Tag ROB della LW o SW
        lsu_value     : in  std_logic_vector(31 downto 0);      -- Dato letto (LW) o dato da scrivere (SW)
        lsu_addr      : in  std_logic_vector(31 downto 0);      -- Indirizzo effettivo (necessario per comunicare al ROB l'indirizzo effettivo della store)
        lsu_dest      : in  std_logic_vector(4 downto 0);       -- Registro destinazione della LW (solo per debug)

        -- Segnali di backpressure verso le unita battute nell'arbitraggio
        lsu_cdb_stall : out std_logic;                          -- '1' se la LSU perde il CDB contro la MUL
        alu_cdb_stall : out std_logic;                          -- '1' se la ALU perde il CDB contro MUL o LSU

        -- Bus CDB singolo condiviso verso ROB, RS (wakeup) e dispatcher (bypass)
        cdb_valid     : out std_logic;                          -- '1' se in questo ciclo un'unita sta trasmettendo
        cdb_tag       : out std_logic_vector(TAG_BITS-1 downto 0); -- Tag ROB dell'istruzione vincitrice
        cdb_value     : out std_logic_vector(31 downto 0);      -- Valore pubblicato sul bus
        cdb_addr      : out std_logic_vector(31 downto 0);      -- Indirizzo LSU, anche zero; il ROB lo usa per le SW
        cdb_dest      : out std_logic_vector(4 downto 0)        -- Registro destinazione per trace e ILA
    );
end entity cdb_arbiter;

architecture rtl of cdb_arbiter is
begin

    -- Logica puramente combinatoria: nello stesso ciclo decide il vincitore e stalla chi deve attendere.
    -- Quindi l'arbitro è un circuito combinatorio di selezione, ossia un multiplexer.
    process(alu_done, alu_tag, alu_value, alu_dest,
            mul_done, mul_tag, mul_value, mul_dest,
            lsu_done, lsu_tag, lsu_value, lsu_addr, lsu_dest)
    begin
        -- Default: bus inattivo e nessuno stallo. Serve per evitare LATCH
        cdb_valid     <= '0';
        cdb_tag       <= (others => '0');
        cdb_value     <= (others => '0');
        cdb_addr      <= (others => '0');
        cdb_dest      <= (others => '0');
        lsu_cdb_stall <= '0';
        alu_cdb_stall <= '0';

        -- Priorita 1: MUL (la pipeline moltiplicatore non puo fermarsi senza perdere il risultato)
        if mul_done = '1' then
            cdb_valid <= '1';
            cdb_tag   <= mul_tag;
            cdb_value <= mul_value;
            cdb_dest  <= mul_dest;

            -- I risultati LSU/ALU concorrenti restano registrati finche ottengono il CDB
            if lsu_done = '1' then
                lsu_cdb_stall <= '1';
            end if;
            if alu_done = '1' then
                alu_cdb_stall <= '1';
            end if;

        -- Priorita 2: LSU (vince se la MUL non sta pubblicando)
        elsif lsu_done = '1' then
            cdb_valid <= '1';
            cdb_tag   <= lsu_tag;
            cdb_value <= lsu_value;
            cdb_addr  <= lsu_addr; -- Trasporta l'indirizzo della store fino al campo target del ROB
            cdb_dest  <= lsu_dest;

            -- Se anche la ALU voleva il bus, resta in attesa congelando il registro di uscita
            if alu_done = '1' then
                alu_cdb_stall <= '1';
            end if;

        -- Priorita 3: ALU (vince quando ne MUL ne LSU richiedono il CDB)
        elsif alu_done = '1' then
            cdb_valid <= '1';
            cdb_tag   <= alu_tag;
            cdb_value <= alu_value;
            cdb_dest  <= alu_dest;
        end if;
    end process;

end architecture rtl;
