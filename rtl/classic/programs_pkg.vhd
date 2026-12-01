-- ROM corrispondenti ad assembly/*.s; indirizzi Mem[...] espressi in byte. L'assembler genera HEX: queste costanti e il golden vanno aggiornati esplicitamente.
-- Questo file definisce i programmi che il core deve eseguire e lo stato iniziale della RAM. Capacità di ciascun programma: 32 parole da 32 bit = 128 byte.
-- L'HW non esegue direttamente le istruzioni ASSEMBLY, ma lavora con la loro codifica binaria, prevista dall'ISA RISC-V. L'esadecimale è una rappresentazione compatta dei 32 bit.
-- Ogni istruzione occupa 4 byte, mentre la ROM è organizzata in parole da 32 bit, quindi il PC viene diviso per 4 per ottenere l'indice esatto della ROM.

-- Scelta Progettuale: programmi e dati iniziali sono definiti statisticamente, così i test risultano deterministici e facilmente ripetibili.
-- Svantaggio: per modificare un programma o i dati iniziali occorre ricompilare il core, il processo non è automatizzato.

library ieee;
use ieee.std_logic_1164.all; -- Tipi logici standard
use work.tomasulo_pkg.all;    -- Importa prog_sel_t (i 6 programmi selezionabili)

-- Contiene le 6 ROM istruzioni (32 parole da 32 bit = 128 byte ciascuna) e la RAM iniziale.
package programs_pkg is
    type rom_t is array (0 to 31) of std_logic_vector(31 downto 0);       -- Memoria da 32 word (indirizzi 0x00..0x7C). Sono le 32 parole di ciascun programma, 32 bit ciascuna.
    type program_roms_t is array (prog_sel_t) of rom_t;                   -- Tabella di 6 ROM indicizzata da prog_sel_t.

    constant PROGRAM_ROMS : program_roms_t := (
        -- 1) Prodotto scalare A[0..1]*B[0..1]: 2*5 + 3*6 = 28 (0x1C), salvato in Mem[24]
        PROG_DOT_PRODUCT => (
            0 => x"00000093",  -- PC 0x00: ADDI x1, x0, 0      (puntatore A = 0)
            1 => x"00C00113",  -- PC 0x04: ADDI x2, x0, 12     (puntatore B = 12)
            2 => x"00000193",  -- PC 0x08: ADDI x3, x0, 0      (accumulatore = 0)
            3 => x"00800213",  -- PC 0x0C: ADDI x4, x0, 8      (limite ciclo: 2 word = 8 byte)
            4 => x"0000A283",  -- PC 0x10: LW   x5, 0(x1)      (loop: carica A[i])
            5 => x"00012303",  -- PC 0x14: LW   x6, 0(x2)      (carica B[i])
            6 => x"026283B3",  -- PC 0x18: MUL  x7, x5, x6     (moltiplica A[i]*B[i], latenza 3)
            7 => x"00408093",  -- PC 0x1C: ADDI x1, x1, 4      (avanza A durante la MUL)
            8 => x"00410113",  -- PC 0x20: ADDI x2, x2, 4      (avanza B durante la MUL)
            9 => x"007181B3",  -- PC 0x24: ADD  x3, x3, x7     (accumula x3 += x7)
            10 => x"00408663", -- PC 0x28: BEQ  x1, x4, +12    (se x1==8 salta a exit PC 0x34)
            11 => x"FE5FF06F", -- PC 0x2C: JAL  x0, -28        (salta a loop PC 0x10)
            12 => x"00000000", -- PC 0x30: .word 0             (sentinella di stop fetch)
            13 => x"00302C23", -- PC 0x34: SW   x3, 24(x0)     (exit: salva 28 in Mem[24])
            others => (others => '0')), -- Resto ROM a 0 (ferma il fetch). Viene utilizzato come sentinella per interrompere il fetch quando il PC supera l'ultima istruzione valida.

        -- 2) Test dipendenze RAW/WAR/WAW e completamento anticipato della ADDI x8 rispetto a MUL
        PROG_DEP_TEST => (
            0 => x"00300093",  -- PC 0x00: ADDI x1, x0, 3      (x1 = 3)
            1 => x"00400113",  -- PC 0x04: ADDI x2, x0, 4      (x2 = 4)
            2 => x"022083B3",  -- PC 0x08: MUL  x7, x1, x2     (x7 = 12, lenta 3 cicli)
            3 => x"00F00413",  -- PC 0x0C: ADDI x8, x0, 15     (x8 = 15, indipendente: sorpassa MUL)
            4 => x"401404B3",  -- PC 0x10: SUB  x9, x8, x1     (x9 = 15 - 3 = 12, RAW su x8)
            5 => x"00838533",  -- PC 0x14: ADD  x10, x7, x8    (x10 = 12 + 15 = 27, RAW su x7 e x8)
            6 => x"002085B3",  -- PC 0x18: ADD  x11, x1, x2    (x11 = 3 + 4 = 7)
            7 => x"06400093",  -- PC 0x1C: ADDI x1, x0, 100    (WAW/WAR su x1: non altera x9 e x11)
            8 => x"03208093",  -- PC 0x20: ADDI x1, x1, 50     (x1 = 150)
            9 => x"00A02023",  -- PC 0x24: SW   x10, 0(x0)     (scrive 27 in Mem[0])
            10 => x"00002603", -- PC 0x28: LW   x12, 0(x0)     (legge 27 da Mem[0])
            11 => x"00C50463", -- PC 0x2C: BEQ  x10, x12, +8   (27==27: salta a exit PC 0x34)
            12 => x"06300693", -- PC 0x30: ADDI x13, x0, 99    (ramo errato: scartata dal flush)
            13 => x"00C02E23", -- PC 0x34: SW   x12, 28(x0)    (exit: salva 27 = 0x1B in Mem[28])
            others => (others => '0')),

        -- 3) Test anti-deadlock LSU: una load bloccata non deve bloccare una load precedente
        PROG_LSU_DEADLOCK => (
            0 => x"02000133",  -- PC 0x00: MUL  x2, x0, x0     (x2 = 0, crea latenza)
            1 => x"020101B3",  -- PC 0x04: MUL  x3, x2, x0     (x3 = 0, dipende da x2)
            2 => x"00002083",  -- PC 0x08: LW   x1, 0(x0)      (load indipendente: x1 = Mem[0] = 2)
            3 => x"0041A203",  -- PC 0x0C: LW   x4, 4(x3)      (dipende da x3: x4 = Mem[4] = 3)
            4 => x"00402423",  -- PC 0x10: SW   x4, 8(x0)      (store di 3 in Mem[8], attende x4)
            5 => x"00100513",  -- PC 0x14: ADDI x10, x0, 1     (ALU indipendente)
            6 => x"00100593",  -- PC 0x18: ADDI x11, x0, 1     (ALU indipendente)
            7 => x"00802283",  -- PC 0x1C: LW   x5, 8(x0)      (legge il 3 prodotto dalla SW precedente)
            others => (others => '0')),

        -- 4) Test store speculativa: la SW sul percorso errato non deve scrivere in RAM
        PROG_FLUSH_STORE => (
            0 => x"00700093",  -- PC 0x00: ADDI x1, x0, 7      (x1 = 7)
            1 => x"02108133",  -- PC 0x04: MUL  x2, x1, x1     (x2 = 49)
            2 => x"021101B3",  -- PC 0x08: MUL  x3, x2, x1     (x3 = 343 = 0x157)
            3 => x"00318463",  -- PC 0x0C: BEQ  x3, x3, +8    (sempre presa verso PC 0x14)
            4 => x"02102023",  -- PC 0x10: SW   x1, 32(x0)     (speculativa: calcola addr 32 ma scartata)
            5 => x"02302223",  -- PC 0x14: SW   x3, 36(x0)     (exit: scrive 343 in Mem[36])
            others => (others => '0')),

        -- 5) Test conformita ISA: x0 immutabile, numeri negativi, JAL con link, overflow low32
        PROG_ISA_X0 => (
            0 => x"06300013",  -- PC 0x00: ADDI x0, x0, 99     (tentativo su x0: ignorato)
            1 => x"FFF00093",  -- PC 0x04: ADDI x1, x0, -1     (x1 = -1)
            2 => x"00700113",  -- PC 0x08: ADDI x2, x0, 7      (x2 = 7)
            3 => x"022081B3",  -- PC 0x0C: MUL  x3, x1, x2     (x3 = -7)
            4 => x"40218233",  -- PC 0x10: SUB  x4, x3, x2     (x4 = -14 = 0xFFFFFFF2)
            5 => x"008002EF",  -- PC 0x14: JAL  x5, +8        (salta a PC 0x1C e salva x5 = 0x18)
            6 => x"06300313",  -- PC 0x18: ADDI x6, x0, 99     (scavalcata dal JAL)
            7 => x"02402023",  -- PC 0x1C: SW   x4, 32(x0)     (salva -14 in Mem[32])
            8 => x"02002383",  -- PC 0x20: LW   x7, 32(x0)     (x7 = -14)
            9 => x"7FF00413",  -- PC 0x24: ADDI x8, x0, 2047   (x8 = 2047)
            10 => x"028404B3", -- PC 0x28: MUL  x9, x8, x8     (2047^2: prepara il successivo prodotto con overflow)
            11 => x"029484B3", -- PC 0x2C: MUL  x9, x9, x9     (quadrato del risultato, ridotto modulo 2^32)
            12 => x"00948533", -- PC 0x30: ADD  x10, x9, x9    (somma su x10)
            13 => x"00A48033", -- PC 0x34: ADD  x0, x9, x10    (scrittura su x0 scartata)
            14 => x"40A48033", -- PC 0x38: SUB  x0, x9, x10    (scrittura su x0 scartata)
            15 => x"02948033", -- PC 0x3C: MUL  x0, x9, x9     (scrittura su x0 scartata)
            16 => x"02002003", -- PC 0x40: LW   x0, 32(x0)     (load eseguita, scrittura in x0 ignorata)
            17 => x"02400593", -- PC 0x44: ADDI x11, x0, 36    (x11 = 36)
            18 => x"FFC5A603", -- PC 0x48: LW   x12, -4(x11)   (offset negativo: carica Mem[32] = -14)
            others => (others => '0')),

        -- 6) Stress test: 12 iterazioni di loop con MUL concatenate, memoria e riuso tag 0..7
        PROG_STRESS => (
            0 => x"00000093",  -- PC 0x00: ADDI x1, x0, 0      (contatore i = 0)
            1 => x"00C00113",  -- PC 0x04: ADDI x2, x0, 12     (limite N = 12)
            2 => x"FFE00193",  -- PC 0x08: ADDI x3, x0, -2     (costante -2)
            3 => x"02318233",  -- PC 0x0C: MUL  x4, x3, x3     (loop: x4 = 4)
            4 => x"023202B3",  -- PC 0x10: MUL  x5, x4, x3     (x5 = -8, RAW su x4)
            5 => x"00108313",  -- PC 0x14: ADDI x6, x1, 1      (x6 = i + 1)
            6 => x"006203B3",  -- PC 0x18: ADD  x7, x4, x6     (x7 = 4 + i + 1)
            7 => x"02702423",  -- PC 0x1C: SW   x7, 40(x0)     (scrive in Mem[40])
            8 => x"02802403",  -- PC 0x20: LW   x8, 40(x0)     (rilegge Mem[40])
            9 => x"00108093",  -- PC 0x24: ADDI x1, x1, 1      (i++)
            10 => x"00208463", -- PC 0x28: BEQ  x1, x2, +8    (se i==12 esce a PC 0x30)
            11 => x"FE1FF06F", -- PC 0x2C: JAL  x0, -32        (torna a loop PC 0x0C)
            12 => x"02802623", -- PC 0x30: SW   x8, 44(x0)     (exit: salva 16 = 0x10 in Mem[44])
            others => (others => '0'))
    );

    -- Dati iniziali comuni della RAM all'avvio e dopo ogni reset, utilizzate da data_mem.vhd (usati da dot_product e lsu_deadlock)
    constant INITIAL_RAM : rom_t := (
        0 => x"00000002", -- Mem[0]  = 2  (vettore A[0])
        1 => x"00000003", -- Mem[4]  = 3  (vettore A[1])
        2 => x"00000004", -- Mem[8]  = 4  (sovrascritta da lsu_deadlock)
        3 => x"00000005", -- Mem[12] = 5  (vettore B[0])
        4 => x"00000006", -- Mem[16] = 6  (vettore B[1])
        5 => x"00000007", -- Mem[20] = 7
        others => (others => '0')); -- Tutte le celle da Mem[24] a Mem[124] partono a 0
end package;