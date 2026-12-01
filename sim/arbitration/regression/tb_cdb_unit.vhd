-- Verifica combinatoria indipendente: 6 ordini x 8 insiemi di richieste.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.env.all;
use work.tomasulo_pkg.all;
entity tb_cdb_unit is end;
architecture sim of tb_cdb_unit is
    type bit_array_t is array (0 to 5) of std_logic;
    type tag_array_t is array (0 to 5) of std_logic_vector(TAG_BITS-1 downto 0);
    type word_array_t is array (0 to 5) of std_logic_vector(31 downto 0);
    type rd_array_t is array (0 to 5) of std_logic_vector(4 downto 0);
    type order_t is array (0 to 2) of integer;
    type all_orders_t is array (0 to 5) of order_t;
    -- Specifica attesa, espressa come sequenza di nomi A=0, M=1, L=2.
    constant EXPECTED : all_orders_t := ((1,2,0),(0,1,2),(0,2,1),(1,0,2),(2,0,1),(2,1,0));
    signal requests : std_logic_vector(2 downto 0) := "000";
    signal valid, a_stall, m_stall, l_stall : bit_array_t;
    signal tags : tag_array_t;
    signal values, addrs : word_array_t;
    signal dests : rd_array_t;
    signal tests_done : std_logic := '0';
begin
    policy_cases : for policy in 0 to 5 generate
        dut : entity work.cdb_arbiter generic map(CDB_POLICY=>policy)
            port map(alu_done=>requests(0),alu_tag=>std_logic_vector(to_unsigned(1,TAG_BITS)),alu_value=>x"000000AA",alu_dest=>"00001",
                     mul_done=>requests(1),mul_tag=>std_logic_vector(to_unsigned(2,TAG_BITS)),mul_value=>x"000000BB",mul_dest=>"00010",
                     lsu_done=>requests(2),lsu_tag=>std_logic_vector(to_unsigned(3,TAG_BITS)),lsu_value=>x"000000CC",lsu_addr=>x"00000028",lsu_dest=>"00011",
                     alu_cdb_stall=>a_stall(policy),mul_cdb_stall=>m_stall(policy),lsu_cdb_stall=>l_stall(policy),
                     cdb_valid=>valid(policy),cdb_tag=>tags(policy),cdb_value=>values(policy),cdb_addr=>addrs(policy),cdb_dest=>dests(policy));
    end generate;
    process
        variable winner : integer;
        variable expected_a,expected_m,expected_l : std_logic;
    begin
        for mask in 0 to 7 loop
            requests <= std_logic_vector(to_unsigned(mask,3));wait for 1 ns;
            for policy in 0 to 5 loop
                winner := -1;
                for rank in 0 to 2 loop
                    if winner=-1 and requests(EXPECTED(policy)(rank))='1' then winner:=EXPECTED(policy)(rank);end if;
                end loop;
                expected_a:='0';expected_m:='0';expected_l:='0';
                if requests(0)='1' and winner/=0 then expected_a:='1';end if;
                if requests(1)='1' and winner/=1 then expected_m:='1';end if;
                if requests(2)='1' and winner/=2 then expected_l:='1';end if;
                assert a_stall(policy)=expected_a and m_stall(policy)=expected_m and l_stall(policy)=expected_l report "CDB unit: stall flags errati" severity failure;
                if winner=-1 then
                    assert valid(policy)='0' and unsigned(tags(policy))=0 and unsigned(values(policy))=0 and unsigned(addrs(policy))=0 and unsigned(dests(policy))=0 report "CDB unit: bus inattivo errato" severity failure;
                else
                    assert valid(policy)='1' and unsigned(tags(policy))=winner+1 and unsigned(dests(policy))=winner+1 report "CDB unit: identita vincitore errata" severity failure;
                    assert unsigned(values(policy))=16#AA#+17*winner report "CDB unit: valore errato" severity failure;
                    if winner=2 then assert unsigned(addrs(policy))=40 severity failure;
                    else assert unsigned(addrs(policy))=0 severity failure;end if;
                end if;
            end loop;
        end loop;
        tests_done<='1';report "[UNIT PASS] arbiter combinations=48";stop;wait;
    end process;
end;
