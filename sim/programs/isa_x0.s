# Verifica x0, aritmetica signed/low32, link JAL e accessi LW/SW.
# Esito: x0=0, x5=24 (0x18), x12=Mem[32]=-14; indirizzi in byte.
ADDI x0, x0, 99     # La scrittura viene ignorata: x0 resta zero.
ADDI x1, x0, -1     # x1=-1, rappresentato da 0xFFFFFFFF.
ADDI x2, x0, 7      # x2=7.
MUL x3, x1, x2      # Prodotto con segno: x3=-7.
SUB x4, x3, x2      # x4=-14, rappresentato da 0xFFFFFFF2.
JAL x5, exit        # Salta a exit e salva PC+4=0x18 in x5.
ADDI x6, x0, 99     # Saltata dalla JAL: x6 resta zero.

exit:
SW x4, 32(x0)       # Salva -14 in Mem[32] al commit.
LW x7, 32(x0)       # Rilegge il dato della store: x7=-14.

# Il secondo quadrato supera i 32 bit: MUL conserva solo i bit bassi.
ADDI x8, x0, 2047   # x8=2047.
MUL x9, x8, x8      # Primo quadrato: x9=4190209, ancora rappresentabile.
MUL x9, x9, x9      # Secondo quadrato, ridotto modulo 2^32.
ADD x10, x9, x9     # Raddoppia il risultato low32.

# Le operazioni dirette a x0 eseguono, ma non ne modificano il contenuto.
ADD x0, x9, x10     # Risultato ALU ignorato al commit.
SUB x0, x9, x10     # Anche la sottrazione lascia x0=0.
MUL x0, x9, x9      # Il prodotto non viene scritto in x0.
LW x0, 32(x0)       # Accesso memoria eseguito; scrittura in x0 ignorata.
ADDI x11, x0, 36    # Base per verificare un offset negativo.
LW x12, -4(x11)     # Legge Mem[36-4]=Mem[32]: x12=-14.
