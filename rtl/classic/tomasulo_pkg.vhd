-- Vengono centralizzati i parametri architetturali e le codifiche interne del core Tomasulo, in modo che siano accessibili a tutti i moduli.

library ieee;
use ieee.std_logic_1164.all; -- Tipi logici standard (std_logic, std_logic_vector)
use ieee.numeric_std.all;    -- Aritmetica signed/unsigned

-- Parametri del core Tomasulo e dimensioni delle code.
-- Nota: se si cambia una dimensione qui, vanno ricompilati tutti i moduli che la usano.
package tomasulo_pkg is
    function clog2(n : positive) return positive; -- Bit per indirizzare n elementi, con minimo 1

    -- Dimensionamento delle code di prenotazione (Reservation Stations), ROB e Instruction Queue
    -- Vengono usate RS separate per permettere alle diverse unità funzionali di lavorare in parallelo senza conflitti.
    constant NUM_ALU_RS  : integer := 4; -- 4 stazioni per operazioni ALU e branch BEQ
    constant NUM_MUL_RS  : integer := 2; -- 2 stazioni per moltiplicazioni MUL
    constant NUM_LSU_RS  : integer := 4; -- 4 stazioni per accessi memoria LW/SW
   
    constant ROB_DEPTH   : integer := 8; -- Reorder Buffer da 8 entry (identifica anche gli 8 tag)
                                         -- Il ROB determina quante istruzioni possono essere in volo contemporaneamente (emesse ma non committate)
                                         -- Abbiamo scelto 8 entry come compromesso tra prestazioni e risorse hardware.
    
    constant TAG_BITS    : integer := clog2(ROB_DEPTH); -- Numero di bit del tag ROB (log2(8) = 3 bit)
    
    constant MUL_LATENCY : integer := 3; -- Numero di stadi registrati della MUL (default 3)
    constant QUEUE_DEPTH : integer := 4; -- Coda istruzioni IQ da 4 entry tra Fetch e Issue

    -- Elenco dei 6 programmi benchmark selezionabili nella ROM (usato da dispatcher, TB e ZedBoard)
    type prog_sel_t is (PROG_DOT_PRODUCT, PROG_DEP_TEST, PROG_LSU_DEADLOCK,
                       PROG_FLUSH_STORE, PROG_ISA_X0, PROG_STRESS);

    -- Codifica interna dell'operazione passata dal dispatcher alle Reservation Stations
    -- Il Dispatcher decodifica l'istruzione RISC-V a 32 bit, ma alle unità interne non serve trasmettere tutta la parola macchina (basta trasmettere un codice operativo compatto)
    -- Questa codifica interna NON è l'opcode RISC-V di 7 bit, ma un codice compatto di 3 bit. 
    -- ESEMPIO: quando il Dispatcher riconosce SUB, genera internamente: issue_op <= ALU_SUB, in modo che RS e ALu sanno quale operazione svolgere.
    subtype alu_op_t is std_logic_vector(2 downto 0);
    constant ALU_ADD : alu_op_t := "000"; -- Somma (ADD, ADDI, e calcolo PC+4 link della JAL)
    constant ALU_SUB : alu_op_t := "001"; -- Sottrazione (SUB)
    constant ALU_MUL : alu_op_t := "010"; -- Moltiplicazione signed sui 32 bit bassi (MUL)
    constant ALU_BEQ : alu_op_t := "011"; -- Confronto uguaglianza per branch (BEQ: 1 se preso, 0 se non preso)
    constant ALU_LW  : alu_op_t := "100"; -- Load Word da RAM (LW)
    constant ALU_SW  : alu_op_t := "101"; -- Store Word verso ROB/RAM (SW)

    -- Opcode standard RISC-V RV32IM (bit 6..0 dell'istruzione a 32 bit)
    constant OPCODE_R_TYPE : std_logic_vector(6 downto 0) := "0110011"; -- Istruzioni registro-registro (ADD, SUB, MUL)
    constant OPCODE_I_TYPE : std_logic_vector(6 downto 0) := "0010011"; -- Istruzioni con immediato (ADDI)
    constant OPCODE_LOAD   : std_logic_vector(6 downto 0) := "0000011"; -- Caricamenti da memoria (LW)
    constant OPCODE_STORE  : std_logic_vector(6 downto 0) := "0100011"; -- Scritture in memoria (SW)
    constant OPCODE_B_TYPE : std_logic_vector(6 downto 0) := "1100011"; -- Salti condizionati (BEQ)
    constant OPCODE_J_TYPE : std_logic_vector(6 downto 0) := "1101111"; -- Salto incondizionato con link (JAL)

    -- Campi funct7 (bit 31..25) per distinguere ADD, SUB e MUL che condividono lo stesso opcode R-type
    constant FUNCT7_ADD   : std_logic_vector(6 downto 0) := "0000000"; -- ADD
    constant FUNCT7_SUB   : std_logic_vector(6 downto 0) := "0100000"; -- SUB
    constant FUNCT7_M_EXT : std_logic_vector(6 downto 0) := "0000001"; -- Estensione M (MUL)
end package;

package body tomasulo_pkg is
    -- Restituisce max(1, log2(n)) per dimensionare tag e puntatori. Nel nostro caso TAG_BITS=clog2(8)=3 bit.
    -- Nel nostro progetto il ROB utilizza il wrap naturale dei puntatori a 3 bit, quindi il codice richiede che la profondità del ROB sia una potenza di 2. 
    function clog2(n : positive) return positive is
        variable bits : positive := 1;
    begin
        while 2**bits < n loop bits := bits + 1; end loop; -- Incrementa i bit finche 2^bits copre n
        return bits;
    end function;
end package body;
