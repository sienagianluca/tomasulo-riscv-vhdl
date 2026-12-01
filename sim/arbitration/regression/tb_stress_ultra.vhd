-- Adattatore della campagna automatica; in Vivado scegliere uno dei sei tb_cdb_*.
library ieee;
use ieee.std_logic_1164.all;
entity tb_stress_ultra is
    generic (ITERATIONS : positive range 1 to 2047 := 1000; CDB_POLICY : natural range 0 to 5 := 1);
end entity;
architecture sim of tb_stress_ultra is
begin
    banco : entity work.banco_stress_ultra
        generic map (ITERATIONS => ITERATIONS, CDB_POLICY => CDB_POLICY);
end architecture;
