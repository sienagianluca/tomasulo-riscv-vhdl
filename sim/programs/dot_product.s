# Prodotto scalare di A=[2,3] e B=[5,6]: 2*5 + 3*6 = 28.
# Gli indirizzi di memoria sono in byte; risultato finale in Mem[24].
ADDI x1, x0, 0       # Puntatore iniziale ad A, indirizzo 0.
ADDI x2, x0, 12      # Puntatore iniziale a B, indirizzo 12.
ADDI x3, x0, 0       # Azzera l'accumulatore.
ADDI x4, x0, 8       # Fine di A: due parole da 4 byte.

loop:
LW x5, 0(x1)        # Carica A[i].
LW x6, 0(x2)        # Carica B[i].
MUL x7, x5, x6      # Calcola A[i]*B[i].
ADDI x1, x1, 4      # Avanza A di una parola; indipendente dalla MUL. Serve per calcolare l'avanzamento del puntatore
ADDI x2, x2, 4      # Avanza B di una parola; indipendente dalla MUL.
ADD x3, x3, x7      # Accumula il prodotto, attendendo x7.
BEQ x1, x4, exit    # Esce dopo il secondo elemento, quando x1=8.
JAL x0, loop        # Ripete il ciclo; il link destinato a x0 e ignorato.
.word 0             # Sentinella: se letta, arresta solo il fetch.

exit:
SW x3, 24(x0)       # Scrive la somma 28 in Mem[24] al commit.
