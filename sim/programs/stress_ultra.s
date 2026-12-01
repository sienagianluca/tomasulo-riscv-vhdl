# Mille iterazioni con dipendenze MUL, accessi memoria, contese CDB e riuso dei tag ROB.
# Esito: Mem[40]=Mem[44]=1004; gli indirizzi di memoria sono in byte.
ADDI x1, x0, 0      # Contatore delle iterazioni completate: i=0.
ADDI x2, x0, 1000   # Limite: mille iterazioni.
ADDI x3, x0, -2     # Costante usata dalle moltiplicazioni.

loop:
MUL x4, x3, x3      # x4=(-2)*(-2)=4.
MUL x5, x4, x3      # x5=-8; dipendenza RAW da x4.
ADDI x6, x1, 1      # x6=i+1; indipendente dalle MUL.
ADD x7, x4, x6      # x7=4+(i+1): assume i valori da 5 a 1004.
SW x7, 40(x0)       # Aggiorna Mem[40] al commit.
LW x8, 40(x0)       # Riceve il valore della store precedente.
ADDI x1, x1, 1      # Incrementa il contatore delle iterazioni.
BEQ x1, x2, exit    # Esce quando il contatore raggiunge 1000.
JAL x0, loop        # Avvia l'iterazione successiva, senza conservare il link.

exit:
SW x8, 44(x0)       # Salva l'ultimo valore letto: Mem[44]=1004.
