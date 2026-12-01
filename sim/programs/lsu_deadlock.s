# Progresso LSU: la load di x4 deve avanzare per sbloccare store e load finale.
# Esito: x4=x5=Mem[8]=3; gli indirizzi di memoria sono in byte.
MUL x2, x0, x0      # x2=0; introduce la latenza della prima MUL.
MUL x3, x2, x0      # x3=0; dipende da x2 e ritarda la base della load di x4.
LW x1, 0(x0)        # Load indipendente: x1=Mem[0]=2.
LW x4, 4(x3)        # Attende x3, poi legge Mem[4]=3.
SW x4, 8(x0)        # Attende il dato x4, poi scrive 3 in Mem[8] al commit.
ADDI x10, x0, 1     # Operazione ALU indipendente dalla catena di memoria.
ADDI x11, x0, 1     # Seconda operazione ALU indipendente.
LW x5, 8(x0)        # Deve osservare il 3 della SW; nel classico ne attende il commit.
