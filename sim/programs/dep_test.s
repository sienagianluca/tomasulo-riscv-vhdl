# Dipendenze RAW, WAR/WAW e completamento fuori ordine con commit ordinato.
# Esito: x1=150, x11=7, x13=0 e Mem[0]=Mem[28]=27; indirizzi in byte.
ADDI x1, x0, 3      # Prima versione di x1: valore 3.
ADDI x2, x0, 4      # x2=4.
MUL x7, x1, x2      # x7=12; attende i produttori di x1 e x2 (RAW).
ADDI x8, x0, 15     # Indipendente dalla MUL: puo completare prima.
SUB x9, x8, x1      # x9=15-3=12; usa la vecchia versione di x1.
ADD x10, x7, x8     # x10=27; attende entrambi i risultati (RAW).
ADD x11, x1, x2     # x11=7; le riscritture successive non alterano gli operandi.
ADDI x1, x0, 100    # Nuova versione x1=100; il renaming preserva gli operandi precedenti.
ADDI x1, x1, 50     # Usa la versione da 100 e produce x1=150.
SW x10, 0(x0)       # Scrive 27 in Mem[0] soltanto al commit.
LW x12, 0(x0)       # Deve ricevere il 27 prodotto dalla store precedente.
BEQ x10, x12, exit  # Salto preso, perche entrambi gli operandi valgono 27.
ADDI x13, x0, 99    # Ramo errato: un eventuale risultato speculativo viene annullato.

exit:
SW x12, 28(x0)      # Consolida il risultato 27 in Mem[28].
