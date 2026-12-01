-- RAT (Register Alias Table): associa ogni registro al tag ROB del produttore piu recente; x0 non viene mai rinominato.
-- Quindi vengono utilizzati gli slot del ROB come contenitori temporanei dei risultati
-- Abbiamo 32 entry, ossia una per ogni registro architetturale.

library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;
use work.tomasulo_pkg.all;

entity rat is
    port (
        clk        : in  std_logic;                          -- Clock di sistema
        rst        : in  std_logic;                          -- Reset sincrono

        flush      : in  std_logic;                          -- Flush su branch mispredict: cancella tutte le mappature speculative

        -- Interrogazione asincrona in fase di Issue per trovare chi produce rs1 e rs2
        rs1_addr   : in  std_logic_vector(4 downto 0);       -- Indice registro sorgente 1
        rs1_busy   : out std_logic;                          -- '1' se esiste un'istruzione in volo che scrive rs1
        rs1_tag    : out std_logic_vector(TAG_BITS-1 downto 0); -- Tag ROB del produttore piu recente di rs1

        rs2_addr   : in  std_logic_vector(4 downto 0);       -- Indice registro sorgente 2
        rs2_busy   : out std_logic;                          -- '1' se rs2 attende un'istruzione nel ROB
        rs2_tag    : out std_logic_vector(TAG_BITS-1 downto 0); -- Tag ROB del produttore piu recente di rs2

        -- Aggiornamento all'Issue: la nuova istruzione diventa il produttore piu recente di issue_rd
        issue_we   : in  std_logic;                          -- '1' quando il dispatcher emette un'istruzione nel ROB
        issue_rd   : in  std_logic_vector(4 downto 0);       -- Registro destinazione dell'istruzione emessa (0 per SW/BEQ)
        issue_tag  : in  std_logic_vector(TAG_BITS-1 downto 0); -- Tag ROB assegnato all'istruzione emessa

        -- Aggiornamento al Commit: libera il registro solo se il tag coincide con quello ancora puntato
        commit_we  : in  std_logic;                          -- '1' quando il ROB ritira una scrittura su registro
        commit_rd  : in  std_logic_vector(4 downto 0);       -- Registro destinazione dell'istruzione in commit
        commit_tag : in  std_logic_vector(TAG_BITS-1 downto 0)  -- Tag ROB dell'istruzione che sta facendo commit
    );
end entity rat;

architecture rtl of rat is

    -- Ogni entry della RAT memorizza se il registro ha una scrittura pendente nel ROB e quale tag la produrra. Quindi ha solo due campi: busy e tag.
    type rat_entry_t is record
        busy : std_logic;                             -- '0' = leggere il RF; '1' = usare il produttore indicato dal tag
        tag  : std_logic_vector(TAG_BITS-1 downto 0); -- Tag ROB del produttore piu recente
    end record;

    -- Tabella da 32 entry (una per ogni registro architetturale x0..x31)
    type rat_array_t is array (0 to 31) of rat_entry_t;
    signal rat_table : rat_array_t := (others => (busy => '0', tag => (others => '0'))); -- Inizialmente tutti i registri pronti nel RF

begin

    -- Lettura combinatoria per rs1: x0 restituisce sempre busy='0' perche non puo mai essere rinominato
    rs1_busy <= '0' when unsigned(rs1_addr) = 0 else rat_table(to_integer(unsigned(rs1_addr))).busy;
    rs1_tag  <= (others => '0') when unsigned(rs1_addr) = 0 else rat_table(to_integer(unsigned(rs1_addr))).tag;

    -- Lettura combinatoria per rs2: garantisce x0 sempre pronto senza dipendenze spurie
    rs2_busy <= '0' when unsigned(rs2_addr) = 0 else rat_table(to_integer(unsigned(rs2_addr))).busy;
    rs2_tag  <= (others => '0') when unsigned(rs2_addr) = 0 else rat_table(to_integer(unsigned(rs2_addr))).tag;

    -- Processo sincrono di aggiornamento della RAT al fronte di salita del clock
    process(clk)
        variable commit_idx : integer range 0 to 31; -- Indice registro in fase di commit
        variable issue_idx  : integer range 0 to 31; -- Indice registro in fase di issue
    begin
        if rising_edge(clk) then

            -- Al flush il branch e al commit: le istruzioni precedenti sono gia consolidate nel RF. Cancellare la RAT elimina le rinomine giovani; il reset la azzera comunque.
            -- Implementazione diversa rispetto a quanto fatto nel RF, possiamo farlo poichè il recovery avviene al commit (lo svantaggio sta proprio nell'aspettare il commit della BEQ)
            if rst = '1' or flush = '1' then
                rat_table <= (others => (busy => '0', tag => (others => '0')));
            else
                commit_idx := to_integer(unsigned(commit_rd));
                issue_idx  := to_integer(unsigned(issue_rd));

                -- Nel VHDL scriviamo prima il commit e poi l'issue in modo da far prevalere l'ultima assegnazione apllicabile
                -- In questo modo le assegnazioni sequenziali alla RAT non modificano retroattivamente gli operandi che la RS ha appena acquisito al fronte

                -- Il commit libera la RAT solo se il tag coincide: se un'istruzione piu giovane ha già sovrascritto la RAT con un nuovo tag, questo commit vecchio NON deve resettare busy.
                if commit_we = '1' and commit_idx /= 0 then
                    if rat_table(commit_idx).busy = '1' and rat_table(commit_idx).tag = commit_tag then
                        rat_table(commit_idx).busy <= '0'; -- Ora il valore definitivo e tornato nel Register File
                    end if;
                end if;

                -- L'Issue sovrascrive la RAT nello stesso ciclo: il nuovo tag diventa subito il produttore piu recente per le istruzioni future (x0 escluso).
                -- Questo è il Register Renaming all'Issue
                if issue_we = '1' and issue_idx /= 0 then
                    rat_table(issue_idx).busy <= '1';
                    rat_table(issue_idx).tag  <= issue_tag;
                end if;
            end if;
        end if;
    end process;

end architecture rtl;
