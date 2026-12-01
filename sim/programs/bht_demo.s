# Solo tomasulo_esteso: dimostrazione BHT e confronto con not-taken statico.
# BHT_ENABLED=true/false nel tb_bht_demo cambia soltanto il predittore.
# Nessuna LW: lo Store-to-Load Forwarding non contribuisce al risultato.
#
# La BEQ a PC 0x18 torna al loop 11 volte (T), poi non torna (NT).
# Quella a PC 0x14 porta alla fase last all'iterazione 12.
# BHT senza alias fra i due branch: indici 6 e 5, rispettivamente.
# Stato finale: x1=x2=12, x3=1, x4=36; Mem[48]=12, Mem[52]=36.
# 55 istruzioni ritirate; .word 0 ferma il fetch e non e' un'istruzione ISA.

    ADDI x1, x0, 0        # 0x00: contatore
    ADDI x2, x0, 12       # 0x04: numero di iterazioni
    ADDI x3, x0, 0        # 0x08: condizione del branch di ritorno
loop:
    ADDI x1, x1, 1        # 0x0C: i++
    ADDI x4, x4, 3        # 0x10: firma += 3
    BEQ  x1, x2, last     # 0x14: NT per 11 iterazioni, T alla dodicesima
back:
    BEQ  x3, x0, loop     # 0x18: T per 11 volte; poi NT, con BHT addestrata
    SW   x1, 48(x0)       # 0x1C: firma contatore
    SW   x4, 52(x0)       # 0x20: firma accumulatore
    .word 0              # 0x24: stop fetch
last:
    ADDI x3, x0, 1        # 0x28: rende falsa la BEQ di ritorno
    JAL  x0, back         # 0x2C: raggiunge lo stesso branch; JAL non usa la BHT
