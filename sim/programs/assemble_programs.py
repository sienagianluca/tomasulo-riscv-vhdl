#!/usr/bin/env python3
"""Assembler RISC-V RV32I per il processore Tomasulo.

Prende in ingresso il percorso di un file sorgente assembly (.s), lo traduce
nel corrispondente codice macchina a 32 bit e genera il file .hex nella stessa
cartella in cui si trova questo script.
"""
import sys
import argparse
import re
from pathlib import Path

# Cartella in cui risiede assemble_programs.py
OUTPUT_DIR = Path(__file__).resolve().parent


def reg(s):
    if not re.fullmatch(r'x([0-9]|[12][0-9]|3[01])', s.lower()):
        raise ValueError(f"Registro non valido: '{s}'. Usare la notazione x0..x31.")
    return int(s[1:])


def signed_imm(text, bits, pc, labels, alignment=1):
    value = labels[text] - pc if text in labels else int(text, 0)
    if not -(1 << (bits - 1)) <= value < (1 << (bits - 1)) or value % alignment:
        raise ValueError(f"Immediato fuori intervallo o non allineato: '{text}'")
    return value & ((1 << bits) - 1)


def assemble(path):
    src_path = Path(path)
    if not src_path.exists():
        raise FileNotFoundError(f"File assembly non trovato: '{path}'")

    labels, lines, pc = {}, [], 0
    for raw in src_path.read_text().splitlines():
        line = raw.split('#')[0].strip()
        if ':' in line:
            label, line = line.split(':', 1)
            label = label.strip()
            if label in labels:
                raise ValueError(f"Etichetta (label) duplicata: '{label}'")
            labels[label] = pc
            line = line.strip()
        if line:
            lines.append((pc, line))
            pc += 4

    if len(lines) > 32:
        raise ValueError(f"La ROM del processore contiene al massimo 32 parole (trovate {len(lines)} istruzioni)")

    words = []
    for pc, line in lines:
        t = re.split(r'[\s,()]+', line.strip())
        t = [x for x in t if x]
        op = t[0].lower()
        if op == '.word' and len(t) == 2:
            word = int(t[1], 0)
        elif op in ('add', 'sub', 'mul') and len(t) == 4:
            f7 = {'add': 0, 'sub': 0x20, 'mul': 1}[op]
            word = f7 << 25 | reg(t[3]) << 20 | reg(t[2]) << 15 | reg(t[1]) << 7 | 0x33
        elif op == 'addi' and len(t) == 4:
            word = signed_imm(t[3], 12, pc, labels) << 20 | reg(t[2]) << 15 | reg(t[1]) << 7 | 0x13
        elif op == 'lw' and len(t) == 4:
            word = signed_imm(t[2], 12, pc, labels) << 20 | reg(t[3]) << 15 | 2 << 12 | reg(t[1]) << 7 | 3
        elif op == 'sw' and len(t) == 4:
            imm = signed_imm(t[2], 12, pc, labels)
            word = (imm >> 5) << 25 | reg(t[1]) << 20 | reg(t[3]) << 15 | 2 << 12 | (imm & 31) << 7 | 0x23
        elif op == 'beq' and len(t) == 4:
            imm = signed_imm(t[3], 13, pc, labels, 4)
            word = (imm >> 12) << 31 | ((imm >> 5) & 63) << 25 | reg(t[2]) << 20 | reg(t[1]) << 15 | ((imm >> 1) & 15) << 8 | ((imm >> 11) & 1) << 7 | 0x63
        elif op == 'jal' and len(t) == 3:
            imm = signed_imm(t[2], 21, pc, labels, 4)
            word = (imm >> 20) << 31 | ((imm >> 1) & 1023) << 21 | ((imm >> 11) & 1) << 20 | ((imm >> 12) & 255) << 12 | reg(t[1]) << 7 | 0x6f
        else:
            raise ValueError(f"Istruzione non supportata: '{line}'")

        if not 0 <= word <= 0xffffffff:
            raise ValueError("Parola fuori intervallo a 32 bit")
        words.append((pc, line, word))

    return words


def main():
    parser = argparse.ArgumentParser(
        description="Assembler RISC-V RV32I per il processore Tomasulo.\n"
                    "Converte un file assembly (.s) in codice macchina e salva il file .hex nella cartella corrente.",
        formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog="Esempi di utilizzo:\n"
               "  python3 assemble_programs.py ../dot_product.s\n"
               "  python3 assemble_programs.py ../dep_test.s\n"
               "  python3 assemble_programs.py percorso/mio_test.s"
    )
    parser.add_argument(
        'file',
        help="Percorso del file sorgente assembly (.s) da assemblare."
    )
    args = parser.parse_args()

    try:
        parsed = assemble(args.file)
    except Exception as e:
        print(f"\n[ERRORE DI COMPILAZIONE] {e}\n", file=sys.stderr)
        sys.exit(1)

    src_path = Path(args.file)
    hex_filename = f"{src_path.stem}.hex"
    out_file = OUTPUT_DIR / hex_filename

    # Salva il file .hex nella cartella di assemble_programs.py
    words = [w[2] for w in parsed]
    out_file.write_text(''.join(f'{w:08X}\n' for w in words))

    print(f"\n===========================================================================")
    print(f" Assemblaggio completato con successo: {src_path.name}")
    print(f" File esadecimale generato: {out_file.resolve()}")
    print(f"===========================================================================")
    print(f"{'PC':<6} {'Codice Hex':<12} {'Binario (32-bit)':<36} {'Istruzione Assembly'}")
    print("-" * 75)
    for pc, line, word in parsed:
        bin_str = f"{word:032b}"
        print(f"0x{pc:02X}   0x{word:08X}   {bin_str}   {line}")
    print("-" * 75)
    print(f"Totale parole: {len(parsed)}/32 (spazio ROM utilizzato: {len(parsed) * 100 // 32}%)\n")


if __name__ == '__main__':
    main()
