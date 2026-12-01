# La store sul ramo errato puo completare, ma non deve modificare la RAM.
# Esito: Mem[32]=0 e Mem[36]=343; gli indirizzi sono in byte.
ADDI x1, x0, 7      # x1=7.
MUL x2, x1, x1      # x2=7*7=49.
MUL x3, x2, x1      # x3=49*7=343; dipende dalla prima MUL.
BEQ x3, x3, exit    # Sempre presa; nel classico provoca il recovery al commit.
SW x1, 32(x0)       # Ramo errato: puo pubblicare sul CDB, ma deve essere annullata.

exit:
SW x3, 36(x0)       # Scrive 343 in Mem[36]; puo essere riemessa dopo il flush.
