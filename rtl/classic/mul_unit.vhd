-- Unita moltiplicatore (MUL completa): prodotto signed sui 32 bit bassi, seguito da MUL_LATENCY registri di pipeline.
-- Nota: la latenza RTL di 3 cicli modella il ritardo architetturale; la mappatura sui DSP48E1 spetta a Vivado.

library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;
use work.tomasulo_pkg.all;

entity mul_unit is
    port (
        clk        : in  std_logic;                          -- Clock di sistema
        rst        : in  std_logic;                          -- Reset sincrono

        flush      : in  std_logic;                          -- Branch flush: svuota tutti gli stadi della pipeline

        -- Ingressi provenienti da mul_rs (nessun segnale di stallo perche ha priorita 1 sul CDB)
        exec_valid : in  std_logic;                          -- '1' quando una MUL entra al primo stadio
        exec_vj    : in  std_logic_vector(31 downto 0);      -- Primo fattore (rs1)
        exec_vk    : in  std_logic_vector(31 downto 0);      -- Secondo fattore (rs2)
        exec_tag   : in  std_logic_vector(TAG_BITS-1 downto 0); -- Tag ROB della MUL
        exec_dest  : in  std_logic_vector(4 downto 0);       -- Registro destinazione (per debug/trace)

        -- Uscita dallo stadio finale della pipeline verso il CDB
        mul_done   : out std_logic;                          -- Validita del risultato nell'ultimo stadio registrato
        mul_tag    : out std_logic_vector(TAG_BITS-1 downto 0); -- Tag ROB trasportato insieme al risultato
        mul_value  : out std_logic_vector(31 downto 0);      -- 32 bit bassi del prodotto
        mul_dest   : out std_logic_vector(4 downto 0)        -- Registro destinazione trasportato per il CDB
    );
end entity mul_unit;

architecture rtl of mul_unit is

    -- Singolo stadio della pipeline MUL: viaggiano insieme validita, tag, risultato e destinazione
    type mul_stage_t is record
        valid : std_logic;
        tag   : std_logic_vector(TAG_BITS-1 downto 0);
        value : std_logic_vector(31 downto 0);
        dest  : std_logic_vector(4 downto 0);
    end record;

    constant EMPTY_STAGE : mul_stage_t := (
        valid => '0',
        tag   => (others => '0'),
        value => (others => '0'),
        dest  => (others => '0')
    );

    -- MUL_LATENCY stadi registrati: pipe(0) cattura il prodotto, l'ultimo lo espone al CDB.
    type pipe_t is array (0 to MUL_LATENCY-1) of mul_stage_t;
    signal pipe : pipe_t := (others => EMPTY_STAGE);

    signal prod_64 : signed(63 downto 0);               -- Prodotto completo 32x32 bit prima del troncamento
    signal prod_32 : std_logic_vector(31 downto 0);     -- Sotto-vettore con i 32 bit meno significativi (ISA MUL)

begin

    -- Si conservano i 32 bit bassi: signed e unsigned danno gli stessi bit bassi del prodotto modulo 2^32.
    prod_64 <= signed(exec_vj) * signed(exec_vk); -- Esegue il prodotto completo combinatorio prima del primo registro

    -- Estrae i 32 bit bassi richiesti dall'istruzione RISC-V MUL
    prod_32 <= std_logic_vector(prod_64(31 downto 0));

    -- Pipeline sincrona non stallabile: ogni fronte di clock avanza il risultato di uno stadio
    process(clk)
    begin
        if rising_edge(clk) then
            -- Su reset o branch flush azzera tutti gli stadi per annullare MUL speculative in volo
            if rst = '1' or flush = '1' then
                pipe <= (others => EMPTY_STAGE);
            else
                -- Stadio 0 cattura il prodotto combinatorio e i metadati della nuova MUL lanciata
                -- Quindi al fronte positivo, il primo stadio acquisisce il risultato della moltiplicazione, il tag ROB, il registro di destinazione e il bit di validità
                pipe(0).valid <= exec_valid;
                pipe(0).tag   <= exec_tag;
                pipe(0).value <= prod_32;
                pipe(0).dest  <= exec_dest;

                -- Questi registri aggiungono latenza e trasportano valid, tag, valore e rd insieme.
                -- La pipeline avanza automaticamente ad ogni fronte di clock
                for i in 1 to MUL_LATENCY-1 loop
                    pipe(i) <= pipe(i-1);
                end loop;
            end if;
        end if;
    end process;

    -- L'ultimo stadio pilota direttamente la richiesta verso l'arbitro CDB (priorita massima garantita). Queste assegnazioni leggono pipe(2)
    mul_done  <= pipe(MUL_LATENCY-1).valid; -- Segnala all'arbitro che l'ultimo stadio contiene un risultato valido (è il bit valid che è stato trasportato attraverso la pipeline)
    mul_tag   <= pipe(MUL_LATENCY-1).tag;
    mul_value <= pipe(MUL_LATENCY-1).value;
    mul_dest  <= pipe(MUL_LATENCY-1).dest;

end architecture rtl;
