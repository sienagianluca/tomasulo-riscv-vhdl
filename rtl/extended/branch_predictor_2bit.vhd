--------------------------------------------------------------------------------
-- ESTENSIONE ARCHITETTURALE: PREDITTORE DINAMICO DI SALTO A 2 BIT (BIMODAL BHT)
-- Target FPGA: Xilinx Zynq-7000 (ZedBoard xc7z020clg484-1)
--
-- Descrizione:
-- Implementa una tabella di predizione di salto (Branch History Table - BHT)
-- con 16 contatori saturanti a 2 bit:
--   "00" : Strongly Not-Taken (Fortemente non preso)
--   "01" : Weakly Not-Taken   (Debolmente non preso - stato iniziale)
--   "10" : Weakly Taken       (Debolmente preso)
--   "11" : Strongly Taken     (Fortemente preso)
-- Viene letta combinatoriamente in Fetch e aggiornata al Commit del branch dal ROB.
--------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity branch_predictor_2bit is
    generic (
        BHT_ENTRIES : natural := 16;  -- Numero di contatori nella BHT (deve essere 2**INDEX_BITS)
        INDEX_BITS  : natural := 4    -- Bit di indirizzo usati (log2(16) = 4 bit)
    );
    port (
        clk             : in  std_logic;                      -- Clock di sistema
        rst             : in  std_logic;                      -- Reset sincrono

        -- Interfaccia di Interrogazione (Fase di Fetch nel dispatcher)
        fetch_pc        : in  std_logic_vector(31 downto 0);  -- PC corrente in fase di Fetch
        is_branch       : in  std_logic;                      -- '1' se l'istruzione prelevata e una BEQ
        branch_imm      : in  std_logic_vector(31 downto 0);  -- Offset di salto B-type esteso a segno
        predict_taken   : out std_logic;                      -- '1' = Predetto preso (usa predict_target), '0' = PC+4
        predict_target  : out std_logic_vector(31 downto 0);  -- Indirizzo di salto predetto (fetch_pc + branch_imm)

        -- Interfaccia di Aggiornamento (Fase di Commit ordinato dal ROB)
        update_valid    : in  std_logic;                      -- '1' quando una BEQ raggiunge il commit nel ROB
        update_pc       : in  std_logic_vector(31 downto 0);  -- PC originale del branch ritirato (indicizza la stessa entry)
        update_taken    : in  std_logic                       -- Esito reale (commit_value(0): '1'=preso, '0'=non preso)
    );
end entity branch_predictor_2bit;

architecture rtl of branch_predictor_2bit is

    -- BHT_ENTRIES contatori saturanti a 2 bit, senza tag del PC
    type bht_table_t is array (0 to BHT_ENTRIES - 1) of std_logic_vector(1 downto 0);

    -- Codifica degli stati saturanti a 2 bit (MSB=1 -> predice preso)
    constant STRONGLY_NOT_TAKEN : std_logic_vector(1 downto 0) := "00";
    constant WEAKLY_NOT_TAKEN   : std_logic_vector(1 downto 0) := "01";
    constant WEAKLY_TAKEN       : std_logic_vector(1 downto 0) := "10";
    constant STRONGLY_TAKEN     : std_logic_vector(1 downto 0) := "11";

    -- Stato iniziale "01": un solo aggiornamento Taken porta a "10", quindi predice preso
    signal bht : bht_table_t := (others => WEAKLY_NOT_TAKEN);

    -- Indici di riga estratti dal PC saltando i 2 bit bassi ("00") dell'allineamento a 4 byte
    signal fetch_idx  : natural range 0 to BHT_ENTRIES - 1;
    signal update_idx : natural range 0 to BHT_ENTRIES - 1;

    signal current_counter : std_logic_vector(1 downto 0); -- Valore letto combinatoriamente per fetch_pc

begin

    -- Verifica statica che INDEX_BITS indirizzi esattamente BHT_ENTRIES voci
    assert BHT_ENTRIES = 2**INDEX_BITS
        report "BHT_ENTRIES deve essere esattamente pari a 2**INDEX_BITS"
        severity failure;

    -- Estrae i bit (5 downto 2) del PC per indicizzare la BHT (ignora i 2 LSB sempre nulli nelle word)
    fetch_idx  <= to_integer(unsigned(fetch_pc(INDEX_BITS + 1 downto 2)));
    update_idx <= to_integer(unsigned(update_pc(INDEX_BITS + 1 downto 2)));

    current_counter <= bht(fetch_idx); -- Lettura asincrona immediata nello stesso ciclo del fetch

    -- Si predice TAKEN solo se e davvero una BEQ e il bit piu significativo del contatore e '1' ("10" o "11")
    predict_taken <= '1' when (is_branch = '1' and current_counter(1) = '1') else '0';

    -- Target del salto predetto: somma tra il PC della BEQ e l'offset immediato B-type
    predict_target <= std_logic_vector(unsigned(fetch_pc) + unsigned(branch_imm));

    -- Aggiornamento sincrono al commit (usa l'esito reale definitivo evitando inquinamento da rami speculativi)
    process(clk)
        variable cnt : std_logic_vector(1 downto 0);
    begin
        if rising_edge(clk) then
            if rst = '1' then
                bht <= (others => WEAKLY_NOT_TAKEN); -- Reset allo stato iniziale debolmente non preso
            elsif update_valid = '1' then
                cnt := bht(update_idx); -- Legge lo stato attuale prima di aggiornare

                if update_taken = '1' then
                    -- Branch realmente preso: avanza verso "11" e satura (un errore singolo da "11" scende a "10")
                    case cnt is
                        when STRONGLY_NOT_TAKEN => bht(update_idx) <= WEAKLY_NOT_TAKEN;
                        when WEAKLY_NOT_TAKEN   => bht(update_idx) <= WEAKLY_TAKEN;
                        when WEAKLY_TAKEN       => bht(update_idx) <= STRONGLY_TAKEN;
                        when STRONGLY_TAKEN     => bht(update_idx) <= STRONGLY_TAKEN;
                        when others             => bht(update_idx) <= WEAKLY_TAKEN;
                    end case;
                else
                    -- Branch realmente non preso: arretra verso "00" e satura
                    case cnt is
                        when STRONGLY_TAKEN     => bht(update_idx) <= WEAKLY_TAKEN;
                        when WEAKLY_TAKEN       => bht(update_idx) <= WEAKLY_NOT_TAKEN;
                        when WEAKLY_NOT_TAKEN   => bht(update_idx) <= STRONGLY_NOT_TAKEN;
                        when STRONGLY_NOT_TAKEN => bht(update_idx) <= STRONGLY_NOT_TAKEN;
                        when others             => bht(update_idx) <= WEAKLY_NOT_TAKEN;
                    end case;
                end if;
            end if;
        end if;
    end process;

end architecture rtl;
