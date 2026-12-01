-- Scoreboard FIFO dei lanci accettati: prodotto low32, ordine, tag e rd.
-- Include bolle, backpressure lunga, flush durante stallo e drain finale.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.env.all;
use work.tomasulo_pkg.all;
entity tb_mul_stall_unit is end;
architecture sim of tb_mul_stall_unit is
    signal clk : std_logic := '0';signal rst : std_logic := '1';signal flush : std_logic := '0';
    signal exec_valid,done,cdb_stall,block_bus : std_logic := '0';
    signal a,b,value : std_logic_vector(31 downto 0) := (others=>'0');
    signal in_tag,out_tag : std_logic_vector(TAG_BITS-1 downto 0) := (others=>'0');
    signal in_rd,out_rd : std_logic_vector(4 downto 0) := (others=>'0');
    signal driver_done,tests_done : std_logic := '0';
    signal accepted,published,cancelled,held_cycles,flush_during_stall : natural := 0;
begin
    clk <= not clk after 5 ns;
    cdb_stall <= block_bus and done;
    uut : entity work.mul_unit port map(clk=>clk,rst=>rst,flush=>flush,cdb_stall=>cdb_stall,
        exec_valid=>exec_valid,exec_vj=>a,exec_vk=>b,exec_tag=>in_tag,exec_dest=>in_rd,
        mul_done=>done,mul_tag=>out_tag,mul_value=>value,mul_dest=>out_rd);
    driver : process
        variable seed : unsigned(31 downto 0) := x"9E3779B9";
    begin
        wait for 20 ns;rst<='0';
        for i in 1 to 1024 loop
            wait until falling_edge(clk);
            seed:=seed xor shift_left(seed,13);seed:=seed xor shift_right(seed,17);seed:=seed xor shift_left(seed,5);
            a<=std_logic_vector(seed);b<=std_logic_vector(not seed);
            in_tag<=std_logic_vector(to_unsigned(i mod 2**TAG_BITS,TAG_BITS));in_rd<=std_logic_vector(to_unsigned(i mod 32,5));
            if i mod 7=0 then exec_valid<='0';else exec_valid<='1';end if;
            if (i>=34 and i<=51) or (i mod 11<=3) then block_bus<='1';else block_bus<='0';end if;
            if i=50 or i=127 or i=256 then flush<='1';else flush<='0';end if;
        end loop;
        wait until falling_edge(clk);exec_valid<='0';block_bus<='0';flush<='0';driver_done<='1';
        wait until tests_done='1' for 200 ns;
        assert tests_done='1' report "MUL unit: drain non completato" severity failure;
        assert accepted=published+cancelled and held_cycles>50 and flush_during_stall>0 report "MUL unit: copertura insufficiente" severity failure;
        report "[UNIT PASS] mul accepted=" & integer'image(accepted) & " published=" & integer'image(published) & " cancelled=" & integer'image(cancelled) & " held_cycles=" & integer'image(held_cycles) & " flush_during_stall=" & integer'image(flush_during_stall);
        stop;wait;
    end process;
    scoreboard : process(clk)
        type packet_t is record value : std_logic_vector(31 downto 0);tag : std_logic_vector(TAG_BITS-1 downto 0);rd : std_logic_vector(4 downto 0);cycle : natural;end record;
        type fifo_t is array (0 to 2047) of packet_t;
        variable fifo : fifo_t;variable head,tail,depth,cycle : natural := 0;
        variable product : unsigned(63 downto 0);
        variable was_stalled : boolean := false;
        variable held_value : std_logic_vector(31 downto 0);variable held_tag : std_logic_vector(TAG_BITS-1 downto 0);variable held_rd : std_logic_vector(4 downto 0);
    begin
        if rising_edge(clk) then
            cycle:=cycle+1;
            if was_stalled then
                assert done='1' and value=held_value and out_tag=held_tag and out_rd=held_rd report "MUL unit: risultato mutato durante backpressure" severity failure;
            end if;
            was_stalled:=cdb_stall='1' and rst='0' and flush='0';held_value:=value;held_tag:=out_tag;held_rd:=out_rd;
            if rst='1' or flush='1' then
                if flush='1' and cdb_stall='1' then flush_during_stall<=flush_during_stall+1;end if;
                cancelled<=cancelled+depth;head:=tail;depth:=0;was_stalled:=false;
            else
                if done='1' and cdb_stall='0' then
                    assert depth>0 report "MUL unit: completamento senza lancio accettato" severity failure;
                    assert value=fifo(head).value and out_tag=fifo(head).tag and out_rd=fifo(head).rd report "MUL unit: prodotto, ordine o metadati errati" severity failure;
                    assert cycle-fifo(head).cycle>=MUL_LATENCY report "MUL unit: latenza minima errata" severity failure;
                    head:=head+1;depth:=depth-1;published<=published+1;
                end if;
                if exec_valid='1' and cdb_stall='0' then
                    product:=unsigned(a)*unsigned(b);fifo(tail):=(std_logic_vector(product(31 downto 0)),in_tag,in_rd,cycle);
                    tail:=tail+1;depth:=depth+1;accepted<=accepted+1;
                end if;
                if cdb_stall='1' then held_cycles<=held_cycles+1;end if;
                if driver_done='1' and depth=0 then tests_done<='1';end if;
            end if;
        end if;
    end process;
end;
