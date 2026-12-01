-- Coda istruzioni FIFO da 4 entry (estesa): oltre a (PC, istruzione) conserva anche il bit di predizione pred_taken.
-- Progetto originale di Riccardo Danei; revisione correttiva commentata.

library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;
use work.tomasulo_pkg.all;

entity instruction_queue is
    generic (
        DEPTH : integer := QUEUE_DEPTH -- Numero di entry della FIFO (default 4)
    );
    port (
        clk              : in  std_logic;                      -- Clock di sistema
        rst              : in  std_logic;                      -- Reset sincrono
        flush            : in  std_logic;                      -- Svuota la coda su branch misprediction

        -- Lato Fetch (scrittura in coda)
        push             : in  std_logic;                      -- Inserisce istruzione, PC e predizione
        push_pc          : in  std_logic_vector(31 downto 0);  -- PC prelevato
        push_instr       : in  std_logic_vector(31 downto 0);  -- Parola istruzione prelevata
        push_pred_taken  : in std_logic := '0';                -- Esito predetto dalla BHT in Fetch per questa istanza di branch
        front_pred_taken : out std_logic := '0';               -- Predizione dell'istruzione in testa, inoltrata al ROB

        -- Lato Issue (lettura dalla testa)
        pop              : in  std_logic;                      -- Estrae l'istruzione in testa quando va in Issue

        empty            : out std_logic;                      -- '1' se coda vuota
        full             : out std_logic;                      -- '1' se coda piena (sospende il Fetch)

        front_pc         : out std_logic_vector(31 downto 0);  -- PC dell'istruzione in testa
        front_instr      : out std_logic_vector(31 downto 0)   -- Istruzione in testa verso Decode/Issue
    );
end entity instruction_queue;

architecture rtl of instruction_queue is

    -- Ogni voce viaggia col proprio pred_taken cosi il ROB al commit sa esattamente cosa aveva previsto il fetch
    type entry_t is record
        pred_taken : std_logic;
        pc         : std_logic_vector(31 downto 0);
        instr      : std_logic_vector(31 downto 0);
    end record;

    constant EMPTY_ENTRY : entry_t := (
        pred_taken => '0',
        pc         => (others => '0'),
        instr      => (others => '0')
    );

    type queue_mem_t is array (0 to DEPTH-1) of entry_t;
    signal mem : queue_mem_t := (others => EMPTY_ENTRY); -- Buffer circolare FIFO

    signal wr_ptr : integer range 0 to DEPTH-1 := 0;     -- Puntatore di scrittura
    signal rd_ptr : integer range 0 to DEPTH-1 := 0;     -- Puntatore di lettura

    signal count  : integer range 0 to DEPTH := 0;       -- Occupazione corrente della FIFO

begin

    empty <= '1' when count = 0 else '0';
    full  <= '1' when count = DEPTH else '0';

    -- Lettura combinatoria della testa della coda
    front_pred_taken <= mem(rd_ptr).pred_taken;
    front_pc         <= mem(rd_ptr).pc;
    front_instr      <= mem(rd_ptr).instr;

    -- Logica sincrona della FIFO circolare
    process(clk)
        variable next_count : integer range 0 to DEPTH;
        variable do_push    : boolean;
        variable do_pop     : boolean;
    begin
        if rising_edge(clk) then

            if rst = '1' or flush = '1' then
                -- Su reset o branch flush azzera coda e puntatori
                mem    <= (others => EMPTY_ENTRY);
                wr_ptr <= 0;
                rd_ptr <= 0;
                count  <= 0;
            else
                next_count := count;

                -- Se piena, non accetta push neppure con pop simultaneo: lo spazio si libera al fronte.
                do_push    := (push = '1' and count < DEPTH);
                do_pop     := (pop = '1' and count > 0);

                if do_push then
                    mem(wr_ptr).pred_taken <= push_pred_taken;
                    mem(wr_ptr).pc         <= push_pc;
                    mem(wr_ptr).instr      <= push_instr;

                    if wr_ptr = DEPTH-1 then
                        wr_ptr <= 0;
                    else
                        wr_ptr <= wr_ptr + 1;
                    end if;
                end if;

                if do_pop then
                    if rd_ptr = DEPTH-1 then
                        rd_ptr <= 0;
                    else
                        rd_ptr <= rd_ptr + 1;
                    end if;
                end if;

                -- Push e pop simultanei lasciano invariato il numero di entry.
                if do_push and not do_pop then
                    next_count := next_count + 1;
                elsif do_pop and not do_push then
                    next_count := next_count - 1;
                end if;

                count <= next_count;
            end if;
        end if;
    end process;

end architecture rtl;
