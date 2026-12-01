-- Variante sperimentale: arbitro CDB con sei ordini fissi selezionabili.
-- La MUL della variante puo trattenere dato e metadati quando perde il bus;
-- ALU e LSU congelano il proprio risultato di uscita se ricevono il segnale di stallo.
-- Progetto originale di Riccardo Danei; revisione correttiva commentata.

library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;
use work.tomasulo_pkg.all;

entity cdb_arbiter is
    generic (CDB_POLICY : natural range 0 to 5 := 1);
    port (
        -- Canale proveniente dalla ALU (operazioni aritmetiche e BEQ)
        alu_done      : in  std_logic;                          -- '1' quando la ALU ha un risultato pronto
        alu_tag       : in  std_logic_vector(TAG_BITS-1 downto 0); -- Tag ROB dell'istruzione ALU
        alu_value     : in  std_logic_vector(31 downto 0);      -- Risultato ALU (o esito 1/0 per BEQ)
        alu_dest      : in  std_logic_vector(4 downto 0);       -- Registro destinazione (solo per debug)

        -- Canale proveniente dalla MUL (ordine scelto con CDB_POLICY)
        mul_done      : in  std_logic;                          -- '1' quando un prodotto esce dallo stadio finale della MUL
        mul_tag       : in  std_logic_vector(TAG_BITS-1 downto 0); -- Tag ROB della MUL
        mul_value     : in  std_logic_vector(31 downto 0);      -- Prodotto a 32 bit bassi
        mul_dest      : in  std_logic_vector(4 downto 0);       -- Registro destinazione (solo per debug)

        -- Canale proveniente dalla LSU (LW completate o indirizzi/dati di SW pronte)
        lsu_done      : in  std_logic;                          -- '1' quando la LSU ha un completamento pronto
        lsu_tag       : in  std_logic_vector(TAG_BITS-1 downto 0); -- Tag ROB della LW o SW
        lsu_value     : in  std_logic_vector(31 downto 0);      -- Dato letto (LW) o dato da scrivere (SW)
        lsu_addr      : in  std_logic_vector(31 downto 0);      -- Indirizzo effettivo (usato dal ROB per le SW)
        lsu_dest      : in  std_logic_vector(4 downto 0);       -- Registro destinazione della LW (solo per debug)

        -- Segnali di backpressure verso le unita battute nell'arbitraggio
        mul_cdb_stall : out std_logic; -- MUL pronta che perde il bus
        lsu_cdb_stall : out std_logic;                          -- '1' se la LSU pronta perde il CDB
        alu_cdb_stall : out std_logic;                          -- '1' se la ALU pronta perde il CDB

        -- Bus CDB singolo condiviso verso ROB, RS (wakeup) e dispatcher (bypass)
        cdb_valid     : out std_logic;                          -- '1' se in questo ciclo un'unita sta trasmettendo
        cdb_tag       : out std_logic_vector(TAG_BITS-1 downto 0); -- Tag ROB dell'istruzione vincitrice
        cdb_value     : out std_logic_vector(31 downto 0);      -- Valore pubblicato sul bus
        cdb_addr      : out std_logic_vector(31 downto 0);      -- Indirizzo LSU, anche zero; il ROB lo usa per le SW
        cdb_dest      : out std_logic_vector(4 downto 0)        -- Registro destinazione per trace e ILA
    );
end entity cdb_arbiter;

-- Politiche: 0=M>L>A, 1=A>M>L, 2=A>L>M, 3=M>A>L, 4=L>A>M, 5=L>M>A.
-- A=ALU, M=MUL, L=LSU. Per ciascuna politica si trattengono tutti i perdenti.
architecture rtl of cdb_arbiter is
    type order_t is array (0 to 2) of natural range 0 to 2;
    type orders_t is array (0 to 5) of order_t;
    constant ORDERS : orders_t := ((1,2,0),(0,1,2),(0,2,1),(1,0,2),(2,0,1),(2,1,0));
begin
    process(all)
        variable requests : std_logic_vector(0 to 2);
        variable winner : integer range -1 to 2;
        variable unit_id : natural range 0 to 2;
    begin
        requests := (alu_done,mul_done,lsu_done);
        winner := -1;
        for priority in 0 to 2 loop
            unit_id := ORDERS(CDB_POLICY)(priority);
            if winner=-1 and requests(unit_id)='1' then winner := unit_id; end if;
        end loop;
        cdb_valid <= '0'; cdb_tag <= (others=>'0'); cdb_value <= (others=>'0');
        cdb_addr <= (others=>'0'); cdb_dest <= (others=>'0');
        alu_cdb_stall <= '0'; mul_cdb_stall <= '0'; lsu_cdb_stall <= '0';
        if alu_done='1' and winner/=0 then alu_cdb_stall <= '1'; end if;
        if mul_done='1' and winner/=1 then mul_cdb_stall <= '1'; end if;
        if lsu_done='1' and winner/=2 then lsu_cdb_stall <= '1'; end if;
        case winner is
            when 0 =>
                cdb_valid <= '1'; cdb_tag <= alu_tag; cdb_value <= alu_value; cdb_dest <= alu_dest;
            when 1 =>
                cdb_valid <= '1'; cdb_tag <= mul_tag; cdb_value <= mul_value; cdb_dest <= mul_dest;
            when 2 =>
                cdb_valid <= '1'; cdb_tag <= lsu_tag; cdb_value <= lsu_value;
                cdb_addr <= lsu_addr; cdb_dest <= lsu_dest;
            when others => null;
        end case;
    end process;
end architecture rtl;
