-- Reservation Stations MUL (2 entry): conservano operandi/tag delle moltiplicazioni fino alla pubblicazione sul CDB.

library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;
use work.tomasulo_pkg.all;

entity mul_rs is
    port (
        clk           : in  std_logic;                          -- Clock di sistema
        rst           : in  std_logic;                          -- Reset sincrono
        flush         : in  std_logic;                          -- Branch flush: svuota le MUL speculative

        mul_rs_full   : out std_logic;                          -- '1' se tutte le NUM_MUL_RS stazioni sono occupate

        -- Interfaccia di Issue dal dispatcher
        issue_we      : in  std_logic;                          -- '1' per inserire una MUL nello slot libero
        issue_rd      : in  std_logic_vector(4 downto 0);       -- Registro destinazione (per debug sul CDB)
        issue_tag     : in  std_logic_vector(TAG_BITS-1 downto 0); -- Tag ROB della MUL
        issue_vj      : in  std_logic_vector(31 downto 0);      -- Valore rs1 se pronto
        issue_vk      : in  std_logic_vector(31 downto 0);      -- Valore rs2 se pronto
        issue_qj_busy : in  std_logic;                          -- '1' se rs1 attende un produttore
        issue_qj_tag  : in  std_logic_vector(TAG_BITS-1 downto 0); -- Tag atteso per rs1
        issue_qk_busy : in  std_logic;                          -- '1' se rs2 attende un produttore
        issue_qk_tag  : in  std_logic_vector(TAG_BITS-1 downto 0); -- Tag atteso per rs2

        -- Snoop sul Common Data Bus (risveglio operandi e liberazione stazione a fine pipeline)
        cdb_valid     : in  std_logic;                          -- '1' quando c'e un broadcast sul CDB
        cdb_tag       : in  std_logic_vector(TAG_BITS-1 downto 0); -- Tag trasmesso sul CDB
        cdb_value     : in  std_logic_vector(31 downto 0);      -- Valore trasmesso sul CDB

        -- Uscita combinatoria verso mul_unit (nessuno stallo perche MUL ha priorita massima sul CDB)
        exec_valid    : out std_logic;                          -- '1' se una MUL pronta entra nella pipeline (quindi la RS presenta un'operazione valida alla FU MUL)
        exec_vj       : out std_logic_vector(31 downto 0);      -- Fattore 1
        exec_vk       : out std_logic_vector(31 downto 0);      -- Fattore 2
        exec_tag      : out std_logic_vector(TAG_BITS-1 downto 0); -- Tag ROB
        exec_dest     : out std_logic_vector(4 downto 0)        -- Registro destinazione
    );
end entity mul_rs;

architecture rtl of mul_rs is

    -- Singola Reservation Station della moltiplicazione
    type mul_entry_t is record
        busy     : std_logic;                          -- '1' = occupata (dalla Issue fino al broadcast CDB)
        in_exec  : std_logic;                          -- '1' = gia entrata in mul_unit (impedisce doppio lancio)
        rob_tag  : std_logic_vector(TAG_BITS-1 downto 0); -- Tag ROB assegnato
        vj       : std_logic_vector(31 downto 0);      -- Fattore 1
        vk       : std_logic_vector(31 downto 0);      -- Fattore 2
        qj_busy  : std_logic;                          -- '1' = attende tag su vj
        qj_tag   : std_logic_vector(TAG_BITS-1 downto 0); -- Tag del produttore di vj
        qk_busy  : std_logic;                          -- '1' = attende tag su vk
        qk_tag   : std_logic_vector(TAG_BITS-1 downto 0); -- Tag del produttore di vk
        dest     : std_logic_vector(4 downto 0);       -- Destinazione architetturale
    end record;

    constant EMPTY_MUL_RS : mul_entry_t := (
        busy     => '0',
        in_exec  => '0',
        rob_tag  => (others => '0'),
        vj       => (others => '0'),
        vk       => (others => '0'),
        qj_busy  => '0',
        qj_tag   => (others => '0'),
        qk_busy  => '0',
        qk_tag   => (others => '0'),
        dest     => (others => '0')
    );

    type mul_array_t is array (0 to NUM_MUL_RS-1) of mul_entry_t; -- Banco delle 2 stazioni MUL
    signal stations : mul_array_t := (others => EMPTY_MUL_RS);

    signal free_idx       : integer range 0 to NUM_MUL_RS-1; -- Primo slot libero trovato
    signal sel_exec_valid : std_logic;                       -- '1' se una MUL pronta parte verso la pipeline
    signal sel_exec_idx   : integer range 0 to NUM_MUL_RS-1; -- Indice della stazione selezionata

begin

    -- Primo processo combinatorio
    -- Cerca la prima entry libera; se tutte occupate alza mul_rs_full verso il dispatcher
    process(stations)
        variable found_free : std_logic;
    begin
        found_free := '0';
        free_idx   <= 0;

        for i in 0 to NUM_MUL_RS-1 loop
            if stations(i).busy = '0' and found_free = '0' then
                found_free := '1';
                free_idx   <= i; -- Prima entry vuota trovata
            end if;
        end loop;

        mul_rs_full <= not found_free; -- Segnala stallo se nessuna entry MUL e disponibile
    end process;

    -- Secondo processo combinatorio
    -- Selezione combinatoria della prima MUL pronta (senza controllo stallo perche la MUL non stalla mai sul CDB)
    -- Le condizioni per poter partire sono: busy = 1, in_exec = qj_busy = qk_busy = 0
    process(stations)
        variable found_ready : std_logic;
    begin
        found_ready    := '0';
        sel_exec_valid <= '0';
        sel_exec_idx   <= 0;
        exec_vj        <= (others => '0');
        exec_vk        <= (others => '0');
        exec_tag       <= (others => '0');
        exec_dest      <= (others => '0');

        for i in 0 to NUM_MUL_RS-1 loop
            -- Parte appena busy='1', non ancora lanciata (in_exec='0') ed entrambi i fattori sono pronti
            if stations(i).busy = '1' and stations(i).in_exec = '0' and
               stations(i).qj_busy = '0' and stations(i).qk_busy = '0' and
               found_ready = '0' then
                found_ready    := '1';
                sel_exec_valid <= '1';
                sel_exec_idx   <= i;
                exec_vj        <= stations(i).vj;
                exec_vk        <= stations(i).vk;
                exec_tag       <= stations(i).rob_tag;
                exec_dest      <= stations(i).dest;
            end if;
        end loop;
    end process;

    exec_valid <= sel_exec_valid; -- Avvia lo stadio 0 di mul_unit

    -- Processo sincrono: aggiornamento stato stazioni, ascolto CDB e allocazione nuove MUL
    process(clk)
    begin
        if rising_edge(clk) then

            if rst = '1' or flush = '1' then
                stations <= (others => EMPTY_MUL_RS); -- Svuota tutto su reset o branch misprediction
            else

                -- Imposta in_exec='1' cosi la MUL entra in pipeline una volta sola
                if sel_exec_valid = '1' then
                    stations(sel_exec_idx).in_exec <= '1';
                end if;

                for i in 0 to NUM_MUL_RS-1 loop
                    if stations(i).busy = '1' then

                        -- La RS resta occupata durante la pipeline MUL e si libera al proprio broadcast CDB.
                        if cdb_valid = '1' and stations(i).in_exec = '1' and stations(i).rob_tag = cdb_tag then
                            stations(i) <= EMPTY_MUL_RS; -- Libera lo slot solo dopo la pubblicazione del prodotto
                        else
                            -- Snoop operando 1: se una MUL attendeva il risultato di un'altra MUL (o ALU/LW), cattura il dato
                            if cdb_valid = '1' and stations(i).qj_busy = '1' and stations(i).qj_tag = cdb_tag then
                                stations(i).vj      <= cdb_value;
                                stations(i).qj_busy <= '0';
                            end if;

                            -- Snoop operando 2
                            if cdb_valid = '1' and stations(i).qk_busy = '1' and stations(i).qk_tag = cdb_tag then
                                stations(i).vk      <= cdb_value;
                                stations(i).qk_busy <= '0';
                            end if;
                        end if;
                    end if;
                end loop;

                -- Una nuova MUL viene inserita nel primo slot libero col tag gia allocato nel ROB.
                -- Quando issue_we = 1 => al fronte succesivo, la RS selezionata acquisice i dati provenienti dal Dispatcher.
                if issue_we = '1' then
                    stations(free_idx).busy    <= '1';
                    stations(free_idx).in_exec <= '0'; -- in_exec viene inizializzata a 0 => la moltiplicazione è stata emessa, ma non è ancora stata lanciata.
                    stations(free_idx).rob_tag <= issue_tag;
                    stations(free_idx).vj      <= issue_vj;
                    stations(free_idx).vk      <= issue_vk;
                    stations(free_idx).qj_busy <= issue_qj_busy;
                    stations(free_idx).qj_tag  <= issue_qj_tag;
                    stations(free_idx).qk_busy <= issue_qk_busy;
                    stations(free_idx).qk_tag  <= issue_qk_tag;
                    stations(free_idx).dest    <= issue_rd;
                end if;
            end if;
        end if;
    end process;

end architecture rtl;
