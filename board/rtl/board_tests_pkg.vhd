library ieee;
use ieee.std_logic_1164.all;
use work.tomasulo_pkg.all;

-- Tabella dei valori attesi su ZedBoard (OLED e LED) per ciascuno dei 6 programmi benchmark.
-- Consente di verificare l'esito hardware senza modificare il codice assembly per aggiungere store artificiali.
package board_tests_pkg is
    type words_t  is array(prog_sel_t) of std_logic_vector(31 downto 0);
    type counts_t is array(prog_sel_t) of natural;
    type names_t  is array(prog_sel_t) of string(1 to 16); -- Ogni riga dell'OLED 128x32 ospita 16 caratteri larghi 8 px

    -- Titoli da mostrare nella riga 0 del display OLED per ognuno dei 6 programmi
    constant TEST_NAMES : names_t := (
        "1 DOT PRODUCT   ", "2 DEPENDENCIES  ", "3 LSU DEADLOCK  ",
        "4 FLUSH STORE   ", "5 ISA X0        ", "6 STRESS        ");

    -- Parola a 32 bit attesa come risultato finale (28, 27, 3, 343, -14 in complemento a due, 16)
    constant EXPECTED_WORD : words_t := (
        x"0000001C", x"0000001B", x"00000003",
        x"00000157", x"FFFFFFF2", x"00000010");

    -- Indirizzo RAM osservato su dbg_mem_addr per catturare il dato prodotto dal test
    constant RESULT_ADDRESS : words_t := (
        x"00000018", x"0000001C", x"00000008",
        x"00000024", x"00000020", x"0000002C");

    -- Numero totale di istruzioni ritirate (commit_ack) attese al completamento di ciascun programma
    constant COMMIT_COUNT : counts_t := (20, 13, 8, 5, 18, 111);

    -- Program Counter dell'ultimo commit atteso (conferma che il controllo di flusso e giunto esattamente a fine programma)
    constant LAST_PC : words_t := (
        x"00000034", x"00000034", x"0000001C",
        x"00000014", x"00000048", x"00000030");
end package;
