-- Unita ALU da 1 ciclo di esecuzione con registro d'uscita congelabile se il CDB e occupato.
-- Esegue somme (ADD, ADDI, link JAL), sottrazioni (SUB) e confronti per salti (BEQ).
-- Progetto originale di Riccardo Danei; revisione correttiva commentata.

library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;
use work.tomasulo_pkg.all;

entity alu is
    port (
        clk        : in  std_logic;                          -- Clock di sistema
        rst        : in  std_logic;                          -- Reset sincrono

        flush      : in  std_logic;                          -- Branch flush: invalida un risultato ALU speculativo in uscita

        -- Ingressi provenienti dalla alu_rs (istruzione selezionata per l'esecuzione)
        exec_valid : in  std_logic;                          -- '1' se una stazione ALU sta lanciando un'operazione
        exec_op    : in  alu_op_t;                           -- Codice operazione (ADD, SUB, BEQ)
        exec_vj    : in  std_logic_vector(31 downto 0);      -- Primo operando (rs1 o PC per JAL)
        exec_vk    : in  std_logic_vector(31 downto 0);      -- Secondo operando (rs2, immediato o 4 per JAL)
        exec_tag   : in  std_logic_vector(TAG_BITS-1 downto 0); -- Tag ROB dell'operazione
        exec_dest  : in  std_logic_vector(4 downto 0);       -- Registro destinazione (per trace/debug)

        cdb_stall  : in  std_logic;                          -- Backpressure dall'arbitro: se '1' congela i registri d'uscita

        -- Uscite registrate verso l'arbitro CDB
        alu_done   : out std_logic;                          -- '1' quando il risultato registrato chiede il CDB
        alu_tag    : out std_logic_vector(TAG_BITS-1 downto 0); -- Tag ROB corrispondente al risultato
        alu_value  : out std_logic_vector(31 downto 0);      -- Risultato a 32 bit (per BEQ: 1=uguali, 0=diversi)
        alu_dest   : out std_logic_vector(4 downto 0)        -- Registro destinazione per trace/debug
    );
end entity alu;

architecture rtl of alu is

    signal alu_result : std_logic_vector(31 downto 0); -- Risultato combinatorio prima del registro di uscita

begin

    -- Rete combinatoria aritmetica: calcola il risultato nello stesso ciclo in cui la RS presenta gli operandi
    process(exec_op, exec_vj, exec_vk)
    begin
        case exec_op is
            when ALU_SUB =>
                -- Sottrazione con segno a 32 bit (complemento a due)
                alu_result <= std_logic_vector(signed(exec_vj) - signed(exec_vk));

            when ALU_BEQ =>
                -- Confronto uguaglianza per branch: produce 1 se preso (rs1 == rs2), 0 altrimenti; il ROB legge value(0)
                if exec_vj = exec_vk then
                    alu_result <= std_logic_vector(to_unsigned(1, 32));
                else
                    alu_result <= (others => '0');
                end if;

            when others =>
                -- Somma generica (copre ADD, ADDI e calcolo di PC+4 per JAL)
                alu_result <= std_logic_vector(signed(exec_vj) + signed(exec_vk));
        end case;
    end process;

    -- Registro di pipeline in uscita (1 ciclo di latenza): trattiene il dato se il CDB e occupato
    process(clk)
    begin
        if rising_edge(clk) then
            -- Su reset o branch flush annulla l'eventuale risultato residuo per non pubblicarlo sul CDB
            if rst = '1' or flush = '1' then
                alu_done  <= '0';
                alu_tag   <= (others => '0');
                alu_value <= (others => '0');
                alu_dest  <= (others => '0');

            -- Aggiorna le uscite solo se il CDB non sta stallando la ALU (altrimenti mantiene intatto il valore in attesa)
            elsif cdb_stall = '0' then
                alu_done  <= exec_valid;
                alu_tag   <= exec_tag;
                alu_value <= alu_result;
                alu_dest  <= exec_dest;
            end if;
        end if;
    end process;

end architecture rtl;
