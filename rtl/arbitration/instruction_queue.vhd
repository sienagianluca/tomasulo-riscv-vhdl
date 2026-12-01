-- Coda istruzioni FIFO da 4 entry (IQ4) tra Fetch e Issue: contiene coppie (PC, istruzione).
-- Disaccoppia il fetch dalla finestra di issue; reset e branch flush la svuotano completamente.
-- Progetto originale di Riccardo Danei; revisione correttiva commentata.

library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;
use work.tomasulo_pkg.all;

entity instruction_queue is
    generic (
        DEPTH : integer := QUEUE_DEPTH -- Profondita parametrica della coda (default 4)
    );
    port (
        clk         : in  std_logic;                      -- Clock di sistema
        rst         : in  std_logic;                      -- Reset sincrono
        flush       : in  std_logic;                      -- Branch flush: scarta le istruzioni prelevate sul ramo errato

        -- Lato Fetch (scrittura in coda)
        push        : in  std_logic;                      -- '1' per inserire l'istruzione appena prelevata
        push_pc     : in  std_logic_vector(31 downto 0);  -- PC dell'istruzione inserita (serve per JAL, BEQ e trace)
        push_instr  : in  std_logic_vector(31 downto 0);  -- Parola istruzione RISC-V a 32 bit

        -- Lato Dispatcher/Issue (lettura dalla testa)
        pop         : in  std_logic;                      -- '1' quando l'istruzione in testa viene emessa in ROB e RS

        empty       : out std_logic;                      -- '1' se la coda e vuota (niente da emettere)
        full        : out std_logic;                      -- '1' se la coda e piena (mette in pausa il fetch)

        front_pc    : out std_logic_vector(31 downto 0);  -- PC dell'istruzione piu vecchia in coda
        front_instr : out std_logic_vector(31 downto 0)   -- Istruzione piu vecchia pronta per la decodifica/issue
    );
end entity instruction_queue;

architecture rtl of instruction_queue is

    -- Singola voce della FIFO: associa sempre ogni istruzione al proprio Program Counter originario
    type entry_t is record
        pc    : std_logic_vector(31 downto 0);
        instr : std_logic_vector(31 downto 0);
    end record;

    constant EMPTY_ENTRY : entry_t := (
        pc    => (others => '0'),
        instr => (others => '0')
    );

    type queue_mem_t is array (0 to DEPTH-1) of entry_t;
    signal mem : queue_mem_t := (others => EMPTY_ENTRY); -- Buffer circolare da DEPTH elementi

    signal wr_ptr : integer range 0 to DEPTH-1 := 0; -- Puntatore di scrittura (tail della FIFO)
    signal rd_ptr : integer range 0 to DEPTH-1 := 0; -- Puntatore di lettura (head della FIFO)

    signal count  : integer range 0 to DEPTH := 0;   -- Numero corrente di istruzioni in coda (0..DEPTH)

begin

    empty <= '1' when count = 0 else '0';     -- Segnala coda vuota
    full  <= '1' when count = DEPTH else '0'; -- Segnala coda piena per fermare ulteriori push dal fetch

    -- Lettura combinatoria della testa: il dispatcher vede subito l'istruzione da decodificare ed emettere
    front_pc    <= mem(rd_ptr).pc;
    front_instr <= mem(rd_ptr).instr;

    -- Logica sincrona della FIFO circolare
    process(clk)
        variable next_count : integer range 0 to DEPTH;
        variable do_push    : boolean;
        variable do_pop     : boolean;
    begin
        if rising_edge(clk) then

            -- Su reset o branch flush azzera buffer e puntatori (tutte le istruzioni in IQ erano post-branch)
            if rst = '1' or flush = '1' then
                mem    <= (others => EMPTY_ENTRY);
                wr_ptr <= 0;
                rd_ptr <= 0;
                count  <= 0;
            else
                next_count := count;

                -- Se piena, non accetta push neppure con pop simultaneo: lo spazio si libera al fronte
                do_push    := (push = '1' and count < DEPTH);

                -- Accetta il pop solo se c'e almeno un'istruzione valida in coda
                do_pop     := (pop = '1' and count > 0);

                if do_push then
                    mem(wr_ptr).pc    <= push_pc;
                    mem(wr_ptr).instr <= push_instr;

                    -- Avanzamento circolare del puntatore di scrittura (torna a 0 dopo DEPTH-1)
                    if wr_ptr = DEPTH-1 then
                        wr_ptr <= 0;
                    else
                        wr_ptr <= wr_ptr + 1;
                    end if;
                end if;

                if do_pop then
                    -- Avanzamento circolare del puntatore di lettura verso la prossima istruzione in programma
                    if rd_ptr = DEPTH-1 then
                        rd_ptr <= 0;
                    else
                        rd_ptr <= rd_ptr + 1;
                    end if;
                end if;

                -- Aggiornamento esatto del contatore: push e pop simultanei nello stesso ciclo lasciano count invariato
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
