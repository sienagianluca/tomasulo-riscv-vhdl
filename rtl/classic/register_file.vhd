-- Register File architetturale: Comprende 32 registri da 32 bit l'uno. Scritture solo al commit; x0 e sempre zero.

library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;

entity register_file is
    port (
        clk          : in  std_logic;                      -- Clock di sistema
        rst          : in  std_logic;                      -- Reset sincrono: azzera tutti i 32 registri

        -- Porte di lettura asincrone per il dispatcher in fase di Issue
        rs1_addr     : in  std_logic_vector(4 downto 0);   -- Indice registro sorgente 1 (x0..x31). Formato da 5 bit per rappresentare i 32 registri 
        rs1_data     : out std_logic_vector(31 downto 0);  -- Valore architetturale di rs1
        rs2_addr     : in  std_logic_vector(4 downto 0);   -- Indice registro sorgente 2 (x0..x31)
        rs2_data     : out std_logic_vector(31 downto 0);  -- Valore architetturale di rs2

        -- Porta di scrittura sincrona pilotata dal ROB al solo Commit (stato preciso)
        -- La porta di scrittura e una perchè il nostro processore è single-commit, quindi ritira al massimo una istruzione per ciclo.
        commit_we    : in  std_logic;                      -- '1' quando il ROB ritira una scrittura su registro
        commit_rd    : in  std_logic_vector(4 downto 0);   -- Registro destinazione da aggiornare
        commit_value : in  std_logic_vector(31 downto 0);  -- Valore consolidato da salvare nel RF

        dbg_dump     : in  std_logic := '0'                -- Solo simulazione: '1' stampa i 32 registri a fine test
    );
end entity register_file;

architecture rtl of register_file is

    -- Banco di 32 registri RISC-V a 32 bit (x0..x31). Crea un'array di 32 parole da 32 bit, quindi in totale avremo 1024 bit (128 byte)
    -- Ogni elemento rapprersenta un registro architetturale: regs(0)=x0, regs(1)=x1, regs(2)=x2....
    type reg_array_t is array (0 to 31) of std_logic_vector(31 downto 0);
    signal regs : reg_array_t := (others => (others => '0')); -- Tutti inizializzati a zero

begin

    -- Processo sincrono di scrittura: aggiorna lo stato architetturale solo al commit (la scrittura avviene sul fronte di salita)
    -- Il CDB non è collegato direttamente alla porta di scrittura del RF, ma il percorso è FU -> CDB -> ROB -> RF.
    process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                regs <= (others => (others => '0')); -- Azzeramento completo dei registri al reset
            -- Lo stato architetturale cambia esclusivamente al commit, e mai per rd=x0.
            elsif commit_we = '1' and unsigned(commit_rd) /= 0 then 
                regs(to_integer(unsigned(commit_rd))) <= commit_value; -- Scrive il risultato consolidato
            end if;
        end if;
    end process;

    -- Lettura combinatoria (asincrona): il dispatcher ottiene subito i dati nello stesso ciclo di Issue; x0 vale sempre 0
    rs1_data <= (others => '0') when unsigned(rs1_addr) = 0 else
                regs(to_integer(unsigned(rs1_addr)));

    -- Lettura combinatoria per rs2 con protezione hardware su x0 = 0
    rs2_data <= (others => '0') when unsigned(rs2_addr) = 0 else
                regs(to_integer(unsigned(rs2_addr)));

    
    -- Blocco di solo debug per i testbench RTL (ignorato dalla sintesi FPGA). Serve per confrontare i registri finali del processore con quelli calcolati dal golden model.
    -- synthesis translate_off
    dump_proc : process(clk)
    begin
        if rising_edge(clk) and dbg_dump = '1' then
            report "[DUMP RF BEGIN]";
            for i in 0 to 31 loop
                assert not is_x(regs(i)) report "Valore sconosciuto nel dump" severity failure; -- Blocca se esistono bit 'X'/'U'
                report "[HW DUMP REG] x" & integer'image(i) & " = " &
                    integer'image(to_integer(signed(regs(i)))); -- Stampa valore signed di ogni registro
            end loop;
            report "[DUMP RF END]";
        end if;
    end process;
    -- synthesis translate_on
end architecture rtl;
