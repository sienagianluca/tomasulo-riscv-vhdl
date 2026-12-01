--------------------------------------------------------------------------------
-- ESTENSIONE ARCHITETTURALE: UNITA DI STORE-TO-LOAD FORWARDING (STLF)
-- Target FPGA: Xilinx Zynq-7000 (ZedBoard xc7z020clg484-1)
--
-- Descrizione:
-- Rete associativa combinatoria (CAM) collegata al ROB: permette a una Load (LW)
-- di prelevare il dato dalla SW collidente piu recente fra quelle precedenti alla load,
-- ancora nel ROB, senza attendere la scrittura al commit.
-- Garantisce l'esattezza architetturale bloccando la Load se tra il match e la Load
-- esiste una Store intermedia con indirizzo ancora sconosciuto.
--------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity lsu_forwarding_unit is
    generic (
        ROB_DEPTH : natural := 8; -- Profondita del ROB (potenza di 2 per wrap tag)
        TAG_BITS  : natural := 3  -- Bit dei tag ROB (log2(8) = 3)
    );
    port (
        -- Richiesta della Load candidata inviata dalla lsu_rs
        load_req            : in  std_logic;                          -- '1' per abilitare il controllo CAM
        load_tag            : in  std_logic_vector(TAG_BITS-1 downto 0); -- Tag ROB della Load candidata
        load_addr           : in  std_logic_vector(31 downto 0);      -- Indirizzo RAM cercato dalla Load
        rob_head_tag        : in  std_logic_vector(TAG_BITS-1 downto 0); -- head_ptr ROB per calcolare l'eta relativa

        -- Vettori di stato esportati in parallelo da tutte le 8 entry del ROB
        rob_entry_busy      : in  std_logic_vector(ROB_DEPTH-1 downto 0); -- Bit busy di ogni entry
        rob_entry_is_store  : in  std_logic_vector(ROB_DEPTH-1 downto 0); -- '1' se l'entry i e una SW
        rob_entry_addr_val  : in  std_logic_vector(ROB_DEPTH-1 downto 0); -- '1' se l'indirizzo della SW i e noto
        rob_entry_data_val  : in  std_logic_vector(ROB_DEPTH-1 downto 0); -- '1' se il dato della SW i e pronto

        -- Vettori appiattiti (8*32 bit) con tutti gli indirizzi e i dati presenti nel ROB
        rob_entry_addrs     : in  std_logic_vector(ROB_DEPTH*32 - 1 downto 0);
        rob_entry_datas     : in  std_logic_vector(ROB_DEPTH*32 - 1 downto 0);

        -- Decisione combinatoria verso ROB e LSU
        forward_hit         : out std_logic;                      -- '1' = dato inoltrato direttamente dal ROB (niente RAM!)
        forward_data        : out std_logic_vector(31 downto 0);  -- Dato copiato dalla SW collidente piu recente
        can_access_mem      : out std_logic;                      -- '1' = nessuna collisione ne incertezza: leggi la RAM
        stall_on_store      : out std_logic                       -- '1' = stallo obbligatorio (store incerta o dato non pronto)
    );
end entity lsu_forwarding_unit;

architecture rtl of lsu_forwarding_unit is

    -- Array comodi a 2 dimensioni ricostruiti dai bus linearizzati in ingresso
    type word_array_t is array (0 to ROB_DEPTH-1) of std_logic_vector(31 downto 0);
    signal addr_array : word_array_t;
    signal data_array : word_array_t;

begin

    -- La sottrazione circolare (tag - rob_head_tag) funziona correttamente solo se ROB_DEPTH = 2**TAG_BITS
    assert ROB_DEPTH = 2**TAG_BITS
        report "ROB_DEPTH deve essere esattamente pari a 2**TAG_BITS per la correttezza dell'aritmetica circolare dei tag"
        severity failure;

    -- Scompatta i bus piatti da ROB_DEPTH*32 bit negli array indicizzati 0..7
    gen_unpack: for i in 0 to ROB_DEPTH-1 generate
        addr_array(i) <= rob_entry_addrs((i+1)*32 - 1 downto i*32);
        data_array(i) <= rob_entry_datas((i+1)*32 - 1 downto i*32);
    end generate gen_unpack;

    -- Processo combinatorio: confronta la Load con tutte le Store precedenti e decide tra Forward, RAM o Stallo
    process(load_req, load_tag, load_addr, rob_head_tag,
            rob_entry_busy, rob_entry_is_store, rob_entry_addr_val, rob_entry_data_val,
            addr_array, data_array)

        variable v_load_age          : unsigned(TAG_BITS-1 downto 0); -- Distanza della Load da head_ptr (eta)
        variable v_store_age         : unsigned(TAG_BITS-1 downto 0); -- Distanza della Store i da head_ptr
        variable v_is_older          : boolean;

        variable v_match_found       : boolean;                       -- True se esiste almeno una Store vecchia con stesso addr
        variable v_match_index       : natural range 0 to ROB_DEPTH-1;-- Indice ROB della Store collidente piu giovane
        variable v_youngest_match    : unsigned(TAG_BITS-1 downto 0); -- Eta della Store collidente piu recente

        variable v_has_unknown       : boolean;                       -- True se esiste una Store vecchia con addr non ancora noto
        variable v_youngest_unknown  : unsigned(TAG_BITS-1 downto 0); -- Eta della Store incerta piu recente

    begin
        -- Default sicuri
        forward_hit        <= '0';
        forward_data       <= (others => '0');
        can_access_mem     <= '0';
        stall_on_store     <= '0';

        v_match_found      := false;
        v_match_index      := 0;
        v_youngest_match   := (others => '0');

        v_has_unknown      := false;
        v_youngest_unknown := (others => '0');

        if load_req = '1' then
            -- Eta = distanza modulare da head_ptr: 0 significa testa (piu vecchia in assoluto)
            v_load_age := unsigned(load_tag) - unsigned(rob_head_tag);

            for i in 0 to ROB_DEPTH-1 loop
                if rob_entry_busy(i) = '1' and rob_entry_is_store(i) = '1' then
                    v_store_age := to_unsigned(i, TAG_BITS) - unsigned(rob_head_tag);

                    -- Solo le Store strettamente precedenti alla Load nel programma possono fornirle il dato
                    v_is_older := (v_store_age < v_load_age);

                    if v_is_older then
                        if rob_entry_addr_val(i) = '0' then
                            -- Store con indirizzo ancora sconosciuto: tiene traccia della piu recente per il controllo intermedio
                            if not v_has_unknown or (v_store_age > v_youngest_unknown) then
                                v_has_unknown      := true;
                                v_youngest_unknown := v_store_age;
                            end if;
                        elsif addr_array(i) = load_addr then
                            -- Collisione confermata: prevale sempre la Store collidente piu vicina alla Load (age maggiore)
                            if not v_match_found or (v_store_age > v_youngest_match) then
                                v_match_found    := true;
                                v_youngest_match := v_store_age;
                                v_match_index    := i;
                            end if;
                        end if;
                    end if;
                end if;
            end loop;

            -- Decisione finale in base ai match e alle store incerte trovate
            if v_match_found then
                if v_has_unknown and (v_youngest_unknown > v_youngest_match) then
                    -- Esiste una store incerta TRA il match e la Load: potrebbe sovrascrivere lo stesso indirizzo -> STALLO
                    forward_hit    <= '0';
                    forward_data   <= (others => '0');
                    can_access_mem <= '0';
                    stall_on_store <= '1';
                elsif rob_entry_data_val(v_match_index) = '1' then
                    -- Inoltra dal match pronto; store incerte piu vecchie del match non ne cambiano il dato.
                    forward_hit    <= '1';
                    forward_data   <= data_array(v_match_index);
                    can_access_mem <= '0';
                    stall_on_store <= '0';
                else
                    -- Match trovato ma il dato della SW non e ancora pronto -> STALLO RAW
                    forward_hit    <= '0';
                    forward_data   <= (others => '0');
                    can_access_mem <= '0';
                    stall_on_store <= '1';
                end if;
            elsif v_has_unknown then
                -- Nessun match noto ma c'e almeno una store con addr ignoto prima della Load -> STALLO conservativo
                forward_hit    <= '0';
                forward_data   <= (others => '0');
                can_access_mem <= '0';
                stall_on_store <= '1';
            else
                -- Nessuna Store collidente e tutte le precedenti hanno indirizzo noto e diverso -> accesso diretto alla RAM
                forward_hit    <= '0';
                forward_data   <= (others => '0');
                can_access_mem <= '1';
                stall_on_store <= '0';
            end if;
        end if;
    end process;

end architecture rtl;
