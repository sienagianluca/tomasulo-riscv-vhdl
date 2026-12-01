-- Stress ULTRA: priorita CDB MUL > ALU > LSU, dalla maggiore alla minore.
-- Set as Top su questo banco e Run Behavioral Simulation; nessun generic da modificare.
library ieee;
use ieee.std_logic_1164.all;

entity tb_cdb_mul_alu_lsu is
end entity;

architecture sim of tb_cdb_mul_alu_lsu is
begin
    banco : entity work.banco_stress_ultra
        generic map (
            ITERATIONS => 1000,
            CDB_POLICY => 3  -- MUL > ALU > LSU
        );
end architecture;
