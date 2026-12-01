-- Stress ULTRA: priorita CDB LSU > ALU > MUL, dalla maggiore alla minore.
-- Set as Top su questo banco e Run Behavioral Simulation; nessun generic da modificare.
library ieee;
use ieee.std_logic_1164.all;

entity tb_cdb_lsu_alu_mul is
end entity;

architecture sim of tb_cdb_lsu_alu_mul is
begin
    banco : entity work.banco_stress_ultra
        generic map (
            ITERATIONS => 1000,
            CDB_POLICY => 4  -- LSU > ALU > MUL
        );
end architecture;
