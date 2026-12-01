#!/usr/bin/env python3
"""Riferimento sequenziale e confronto rigoroso dei log RTL.

Supporta solo ADD, SUB, ADDI, MUL, LW, SW, BEQ, JAL. La parola zero e
una sentinella di fine programma, non una NOP standard. Nessun PASS su
dump mancanti, istruzioni sconosciute o limite di esecuzione raggiunto.
"""
import argparse
import gzip
import json
import re
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parent
PROG_DIR = ROOT / 'programs' if (ROOT / 'programs').exists() else ROOT.parent / 'programs'


def int32(value):
    value &= 0xffffffff
    return value if value < 0x80000000 else value - 0x100000000


def sign(value, bits):
    return value if value < 1 << (bits-1) else value - (1 << bits)


def decode(word):
    op, f3, f7 = word & 127, (word >> 12) & 7, word >> 25
    rd, rs1, rs2 = (word >> 7) & 31, (word >> 15) & 31, (word >> 20) & 31
    sources, imm = [], 0
    if op == 0x33 and f3 == 0 and f7 in (0, 0x20, 1):
        name = {0: 'ADD', 0x20: 'SUB', 1: 'MUL'}[f7]; sources = [rs1, rs2]
    elif op == 0x13 and f3 == 0:
        name = 'ADDI'; sources = [rs1]; imm = sign(word >> 20, 12)
    elif op == 3 and f3 == 2:
        name = 'LW'; sources = [rs1]; imm = sign(word >> 20, 12)
    elif op == 0x23 and f3 == 2:
        name = 'SW'; sources = [rs1, rs2]; rd = 0
        imm = sign(((word >> 25) << 5) | ((word >> 7) & 31), 12)
    elif op == 0x63 and f3 == 0:
        name = 'BEQ'; sources = [rs1, rs2]; rd = 0
        imm = sign((word >> 31) << 12 | ((word >> 7) & 1) << 11 |
                   ((word >> 25) & 63) << 5 | ((word >> 8) & 15) << 1, 13)
    elif op == 0x6f:
        name = 'JAL'
        imm = sign((word >> 31) << 20 | ((word >> 12) & 255) << 12 |
                   ((word >> 20) & 1) << 11 | ((word >> 21) & 1023) << 1, 21)
    else:
        raise ValueError(f'Istruzione non supportata: 0x{word:08X}')
    return dict(name=name, rd=rd, rs1=rs1, rs2=rs2, sources=sources, imm=imm)


INITIAL_MEM_MAP = {0: 2, 4: 3, 8: 4, 12: 5, 16: 6, 20: 7}

EMBEDDED_PROGRAMS = {
    'dep_test': [0x00300093, 0x00400113, 0x022083B3, 0x00F00413, 0x401404B3, 0x00838533, 0x002085B3, 0x06400093, 0x03208093, 0x00A02023, 0x00002603, 0x00C50463, 0x06300693, 0x00C02E23],
    'dot_product': [0x00000093, 0x00C00113, 0x00000193, 0x00800213, 0x0000A283, 0x00012303, 0x026283B3, 0x00408093, 0x00410113, 0x007181B3, 0x00408663, 0xFE5FF06F, 0x00000000, 0x00302C23],
    'flush_store': [0x00700093, 0x02108133, 0x021101B3, 0x00318463, 0x02102023, 0x02302223],
    'isa_x0': [0x06300013, 0xFFF00093, 0x00700113, 0x022081B3, 0x40218233, 0x008002EF, 0x06300313, 0x02402023, 0x02002383, 0x7FF00413, 0x028404B3, 0x029484B3, 0x00948533, 0x00A48033, 0x40A48033, 0x02948033, 0x02002003, 0x02400593, 0xFFC5A603],
    'lsu_deadlock': [0x02000133, 0x020101B3, 0x00002083, 0x0041A203, 0x00402423, 0x00100513, 0x00100593, 0x00802283],
    'stress': [0x00000093, 0x00C00113, 0xFFE00193, 0x02318233, 0x023202B3, 0x00108313, 0x006203B3, 0x02702423, 0x02802403, 0x00108093, 0x00208463, 0xFE1FF06F, 0x02802623],
    'bht_demo': [0x00000093, 0x00C00113, 0x00000193, 0x00108093, 0x00320213, 0x00208A63, 0xFE018AE3, 0x02102823, 0x02402A23, 0x00000000, 0x00100193, 0xFEDFF06F],
    'stress_ultra': [0x00000093, 0x3E800113, 0xFFE00193, 0x02318233, 0x023202B3, 0x00108313, 0x006203B3, 0x02702423, 0x02802403, 0x00108093, 0x00208463, 0xFE1FF06F, 0x02802623],
}


def initial_memory():
    json_path = PROG_DIR / 'initial_memory.json'
    if json_path.exists():
        data = json.loads(json_path.read_text())
        return [int32(data.get(str(a), 0)) for a in range(0, 128, 4)]
    return [int32(INITIAL_MEM_MAP.get(a, 0)) for a in range(0, 128, 4)]


def check_address(addr):
    if addr % 4 or not 0 <= addr < 128:
        raise ValueError(f'Accesso non allineato o fuori dai 128 byte: {addr}')
    return addr // 4


def load_program(name):
    hex_path = PROG_DIR / f'{name}.hex'
    if hex_path.exists():
        return [int(w, 16) for w in hex_path.read_text().split()]
    if name in EMBEDDED_PROGRAMS:
        return list(EMBEDDED_PROGRAMS[name])
    raise ValueError(f"Programma non trovato: {name}")


def format_inst(d, pc):
    name = d['name']
    rd, rs1, rs2, imm = d['rd'], d['rs1'], d['rs2'], d['imm']
    if name in ('ADD', 'SUB', 'MUL'):
        return f"{name:<4} x{rd}, x{rs1}, x{rs2}"
    elif name == 'ADDI':
        return f"{name:<4} x{rd}, x{rs1}, {imm}"
    elif name == 'LW':
        return f"{name:<4} x{rd}, {imm}(x{rs1})"
    elif name == 'SW':
        return f"{name:<4} x{rs2}, {imm}(x{rs1})"
    elif name == 'BEQ':
        target = (pc + imm) & 0xffffffff
        return f"{name:<4} x{rs1}, x{rs2}, target=0x{target:02x}"
    elif name == 'JAL':
        target = (pc + imm) & 0xffffffff
        return f"{name:<4} x{rd}, target=0x{target:02x}"
    return name


def execute(words, max_instructions=10000, trace_steps=False):
    regs, mem, trace, pc = [0]*32, initial_memory(), [], 0
    if trace_steps:
        print("\n--- STATO INIZIALE MEMORIA RAM (pre-avvio) ---")
        for addr, val in enumerate(mem):
            if val != 0:
                print(f"  MEM[{addr:2d}] (addr={addr*4:2d}) = {val} (0x{val & 0xffffffff:08x})")
        print("  (tutte le altre celle di memoria RAM sono a 0)")
        print(f"\n{'Passo':<7} | {'PC':<7} | {'Istruzione Assembler':<26} | {'Effetto su Registri / Memoria / Flusso':<45}")
        print("-" * 92)
    for step in range(max_instructions):
        word = 0
        if 0 <= pc < 128 and pc % 4 == 0 and pc//4 < len(words):
            word = words[pc//4]
        if word == 0:
            if trace_steps:
                print(f"[{len(trace)+1:3d}]   | PC=0x{pc:02x}  | {'(SENTINELLA 0x0)':<26} | Programma terminato (fine codice)")
                print("-" * 92)
            return dict(regs=regs, mem=mem, trace=trace)
        d = decode(word); op = d['name']; a, b = regs[d['rs1']], regs[d['rs2']]
        event = dict(type='REG', pc=pc, rd=d['rd'], val=0, addr=0, target=0)
        next_pc = pc + 4
        action = ""
        if op == 'ADD': value = a + b
        elif op == 'SUB': value = a - b
        elif op == 'ADDI': value = a + d['imm']
        elif op == 'MUL': value = a * b
        elif op == 'LW':
            value = mem[check_address(int32(a + d['imm']))]
        elif op == 'SW':
            addr = int32(a + d['imm']); mem[check_address(addr)] = b
            event.update(type='MEM', addr=addr, val=b); value = 0
            action = f"MEM[{addr // 4:2d}] (addr={addr}) <= x{d['rs2']} ({b})"
        elif op == 'BEQ':
            # Etichetta storica della trace: FLUSH significa BEQ presa.
            # Il recovery reale dipende anche dalla predizione RTL.
            event['type'] = 'FLUSH' if a == b else 'BRANCH'
            if a == b:
                next_pc = (pc + d['imm']) & 0xffffffff; event['target'] = next_pc
                action = f"Salto PRESO (x{d['rs1']} == x{d['rs2']} = {a}) -> Next PC = 0x{next_pc:02x}"
            else:
                action = f"Salto NON PRESO (x{d['rs1']}={a} != x{d['rs2']}={b}) -> Next PC = 0x{next_pc:02x}"
            value = 0
        elif op == 'JAL':
            next_pc = (pc + d['imm']) & 0xffffffff; value = pc + 4
            if d['rd']:
                action = f"x{d['rd']} <= 0x{value:02x} (link PC+4) -> Next PC = 0x{next_pc:02x}"
            else:
                action = f"Salto incondizionato (x0 resta 0) -> Next PC = 0x{next_pc:02x}"
        if event['type'] == 'REG':
            if d['rd']:
                val32 = int32(value)
                regs[d['rd']] = val32; event['val'] = val32
                if not action:
                    action = f"x{d['rd']:<2d} <= {val32:d} (0x{val32 & 0xffffffff:08x})"
            else:
                # Ritiro valido, ma nessuna scrittura architetturale su x0.
                event['type'] = 'OTHER'
                if not action:
                    action = f"x0 invariato a 0 (scartato risultato {int32(value)})"
        if trace_steps:
            inst_str = format_inst(d, pc)
            print(f"[{len(trace)+1:3d}]   | PC=0x{pc:02x}  | {inst_str:<26s} | {action}")
        event['op'] = op
        trace.append(event); pc = next_pc
    raise ValueError('Limite istruzioni raggiunto: programma non terminato')


def fields(line, marker, required):
    """Rifiuta anche un evento quasi corretto, invece di ignorarlo."""
    payload = line.split(marker, 1)[1].strip()
    tokens = payload.split()
    result = {}
    for token in tokens:
        key, sep, value = token.partition('=')
        if not sep or key in result: raise ValueError(f'Evento malformato: {line}')
        result[key] = value
    if set(result) != set(required.split()): raise ValueError(f'Campi errati: {line}')
    return result


def parse_log(path):
    trace, cdb, issues, regs, mem = [], [], [], {}, {}
    markers = {k: 0 for k in ('RF BEGIN', 'RF END', 'RAM BEGIN', 'RAM END')}
    run, complete, live = None, None, {}
    policy, measurement, samples = None, None, []
    # I log della campagna lunga sono compressi senza perdere eventi.
    opener = gzip.open if Path(path).suffix == '.gz' else open
    with opener(path, 'rt', errors='strict') as stream:
        lines = stream.read().splitlines()
    # Il ROB e il monitor sono processi VHDL separati: la loro stampa nello
    # stesso fronte puo avere ordine diverso. Associa quindi le predizioni ai
    # branch nell'ordine di commit, indipendentemente dall'ordine delle righe.
    predictions = []
    extended = any('[EXTENDED]' in line for line in lines)
    for line in lines:
        if '[BRANCH PREDICTION]' in line:
            p = fields(line, '[BRANCH PREDICTION]', 'pc predicted actual miss')
            p = {k:int(v, 16) if k == 'pc' else int(v.strip("'")) for k,v in p.items()}
            if any(p[k] not in (0,1) for k in ('predicted','actual','miss')) or p['miss'] != (p['predicted'] ^ p['actual']):
                raise ValueError('Predizione o misprediction non coerente')
            predictions.append(p)
    extended = extended or bool(predictions)
    prediction_index = 0
    recoveries, reported_recoveries = [], []
    for raw in lines:
        line = raw.strip()
        if complete is not None and any(m in line for m in ('[RUN]', '[ISSUE]', '[CDB]', '[COMMIT]', '[DUMP ', '[HW DUMP', '[SAMPLE]', '[MEASUREMENTS]', '[ARBITRATION]', '[EXTENDED]', '[BRANCH PREDICTION]', '[RECOVERY]')):
            raise ValueError('Evento dopo SIM COMPLETE')
        if re.search(r'ERROR:|FATAL|Failure:|assertion failure', line, re.I):
            raise ValueError(f'Errore nel log: {line}')
        if '[ARBITRATION]' in line:
            if policy is not None: raise ValueError('Politica di arbitraggio duplicata')
            policy = int(fields(line, '[ARBITRATION]', 'policy')['policy'])
            if not 0 <= policy < 6: raise ValueError('Politica di arbitraggio non valida')
        elif '[MEASUREMENTS]' in line:
            if measurement is not None: raise ValueError('Intestazione misure duplicata')
            measurement = {k:int(v) for k,v in fields(line, '[MEASUREMENTS]', 'format clock_ns').items()}
            if measurement['format'] != 1 or measurement['clock_ns'] <= 0:
                raise ValueError('Formato o periodo delle misure non valido')
        elif '[SAMPLE]' in line:
            sample = {k:int(v) for k,v in fields(line, '[SAMPLE]', 'cycle empty valid can_issue rob_full alu mul lsu').items()}
            if any(v not in (0,1) for k,v in sample.items() if k != 'cycle'):
                raise ValueError('Segnale di misura non binario')
            if sample['cycle'] != len(samples)+1: raise ValueError('Campioni mancanti, duplicati o fuori ordine')
            samples.append(sample)
        elif '[RUN]' in line:
            if run is not None: raise ValueError('RUN duplicato')
            run = fields(line, '[RUN]', 'program rob alu mul_rs lsu latency queue')
        elif '[ISSUE]' in line:
            e = fields(line, '[ISSUE]', 'cycle pc tag')
            e = {k: int(v, 16 if k == 'pc' else 10) for k, v in e.items()}
            if e['tag'] in live: raise ValueError('Tag riutilizzato prima del commit/flush')
            e['id'] = len(issues); issues.append(e); live[e['tag']] = e
        elif '[CDB]' in line:
            e = fields(line, '[CDB]', 'cycle tag val rd')
            e = {k: int(v) for k, v in e.items()}
            if e['tag'] not in live: raise ValueError('CDB senza issue attivo')
            e['id'] = live[e['tag']]['id']; cdb.append(e)
        elif '[COMMIT]' in line:
            e = fields(line, '[COMMIT]', 'cycle type pc tag rd val addr target')
            e = {k: v if k == 'type' else int(v, 16 if k in ('pc','target') else 10) for k, v in e.items()}
            if e['tag'] not in live or live[e['tag']]['pc'] != e['pc']:
                raise ValueError('Commit senza issue corrispondente')
            e['id'] = live.pop(e['tag'])['id']
            recovery = e['type'] == 'FLUSH'
            if e['type'] in ('BRANCH','FLUSH') and extended:
                if prediction_index >= len(predictions):
                    raise ValueError('Manca la predizione di un branch ritirato')
                p = predictions[prediction_index]; prediction_index += 1
                if p['pc'] != e['pc'] or p['actual'] != e['val']:
                    raise ValueError('Predizione non associata al branch ritirato')
                # I sei banchi storici chiamano FLUSH ogni BEQ presa; ULTRA
                # etichetta invece il recovery. Normalizza l'esito per il
                # golden, ma annulla i tag giovani soltanto se miss=1.
                e['type'] = 'FLUSH' if p['actual'] else 'BRANCH'
                recovery = bool(p['miss'])
            if recovery:
                live.clear()
                recoveries.append({k:e[k] for k in ('cycle','pc','target')})
            trace.append(e)
        elif '[RECOVERY]' in line:
            e = fields(line, '[RECOVERY]', 'cycle pc target')
            reported_recoveries.append({k:int(v, 10 if k == 'cycle' else 16) for k,v in e.items()})
        elif '[HW DUMP REG]' in line:
            m = re.fullmatch(r'.*\[HW DUMP REG\] x(\d+) = (-?\d+)', line)
            if not m or markers['RF BEGIN'] != 1 or markers['RF END']: raise ValueError('Dump RF malformato')
            r, v = map(int, m.groups())
            if r in regs or not 0 <= r < 32: raise ValueError('Registro duplicato/non valido')
            regs[r] = v
        elif '[HW DUMP MEM]' in line:
            m = re.fullmatch(r'.*\[HW DUMP MEM\] addr=(\d+) val=(-?\d+)', line)
            if not m or markers['RAM BEGIN'] != 1 or markers['RAM END']: raise ValueError('Dump RAM malformato')
            a, v = map(int, m.groups()); check_address(a)
            if a in mem: raise ValueError('Indirizzo duplicato')
            mem[a] = v
        elif '[DUMP ' in line:
            m = re.fullmatch(r'.*\[DUMP (RF BEGIN|RF END|RAM BEGIN|RAM END)\]', line)
            if not m: raise ValueError('Delimitatore dump malformato')
            key = m[1]; markers[key] += 1
            if markers[key] != 1: raise ValueError('Dump duplicato')
        elif '[SIM COMPLETE]' in line:
            if complete is not None: raise ValueError('Completamento duplicato')
            complete = fields(line, '[SIM COMPLETE]', 'program commits cycles')
    if run is None or complete is None: raise ValueError('Manca RUN o SIM COMPLETE')
    if prediction_index != len(predictions): raise ValueError('Predizione senza branch ritirato')
    if reported_recoveries and reported_recoveries != recoveries:
        raise ValueError('Eventi RECOVERY non coerenti con le misprediction')
    if any(v != 1 for v in markers.values()): raise ValueError('Dump incompleto o assente')
    if set(regs) != set(range(32)) or set(mem) != set(range(0,128,4)):
        raise ValueError('Servono 32 registri e 32 parole RAM, inclusi gli zeri')
    if not trace or len(trace) != int(complete['commits']): raise ValueError('Conteggio commit errato')
    cycles = [e['cycle'] for e in trace]
    if cycles != sorted(set(cycles)) or int(complete['cycles']) != cycles[-1]:
        raise ValueError('Cicli commit non strettamente crescenti o metrica errata')
    if samples or measurement is not None:
        if measurement is None or policy is None or len(samples) != int(complete['cycles']):
            raise ValueError('Misure incomplete: servono intestazione, politica e un campione per ciclo utile')
    return dict(trace=trace, cdb=cdb, issues=issues, regs=regs, mem=mem, run=run, complete=complete,
                policy=policy, measurement=measurement, samples=samples, recoveries=recoveries)



POLICIES = ['MUL>LSU>ALU','ALU>MUL>LSU','ALU>LSU>MUL','MUL>ALU>LSU','LSU>ALU>MUL','LSU>MUL>ALU']


def measured_performance(actual):
    """Misure dai segnali registrati nel log, separate dall'oracolo sequenziale.
    Campioni pre-fronte, dal primo ciclo fuori reset all'ultimo commit utile.
    I vecchi log privi di campioni conservano il solo confronto funzionale.
    """
    if not actual['samples']: return {}
    metrics = {k:0 for k in ('issue_stall','issue_rob_stall','issue_rs_stall','empty_cycles',
               'flush_cycles','invalid_cycles','no_issue','alu_cdb_stall','mul_cdb_stall',
               'lsu_cdb_stall','max_issue_stall','max_mul_cdb_stall','max_no_commit')}
    events = {}
    for key in ('issues','cdb','trace'):
        items = actual[key];events[key] = {e['cycle']:e for e in items}
        if len(events[key]) != len(items): raise ValueError('Piu eventi dello stesso tipo nello stesso ciclo')
    last = int(actual['complete']['cycles'])
    if any(not 1 <= c <= last for v in events.values() for c in v):
        raise ValueError('Evento fuori dalla finestra delle misure')
    issue_run = mul_run = commit_gap = occupancy = 0
    depth = int(actual['run']['rob'])
    if depth < 1: raise ValueError('Dimensione ROB non valida')
    words = load_program(actual['run']['program'])
    order = POLICIES[actual['policy']].lower().split('>')
    recovery_cycles = {e['cycle'] for e in actual['recoveries']}
    for sample in actual['samples']:
        cycle = sample['cycle'];issued = cycle in events['issues'];commit = events['trace'].get(cycle)
        flush = cycle in recovery_cycles
        if sample['rob_full'] != int(occupancy==depth): raise ValueError('ROB full non coerente con issue e commit')
        if sample['can_issue'] != int(issued): raise ValueError('can_issue non coerente con la trace di issue')
        if issued and (sample['empty'] or not sample['valid'] or flush or sample['rob_full']):
            raise ValueError('Issue incompatibile con i segnali campionati')
        blocked = not sample['empty'] and sample['valid'] and not flush and not sample['can_issue']
        if blocked:
            metrics['issue_stall'] += 1
            metrics['issue_rob_stall' if sample['rob_full'] else 'issue_rs_stall'] += 1
            issue_run += 1;metrics['max_issue_stall'] = max(metrics['max_issue_stall'],issue_run)
        else: issue_run = 0
        if not issued:
            metrics['no_issue'] += 1
            if flush: metrics['flush_cycles'] += 1
            elif sample['empty']: metrics['empty_cycles'] += 1
            elif not sample['valid']: metrics['invalid_cycles'] += 1
        if commit is None:
            commit_gap += 1;metrics['max_no_commit'] = max(metrics['max_no_commit'],commit_gap)
        else: commit_gap = 0
        for unit in ('alu','mul','lsu'): metrics[unit+'_cdb_stall'] += sample[unit]
        if sample['mul']:
            mul_run += 1;metrics['max_mul_cdb_stall'] = max(metrics['max_mul_cdb_stall'],mul_run)
        else: mul_run = 0
        # Un perdente pronto implica un vincitore di priorita maggiore sul CDB.
        completion = events['cdb'].get(cycle)
        if sum(sample[u] for u in ('alu','mul','lsu')) > 2 or (any(sample[u] for u in order) and completion is None):
            raise ValueError('Stalli CDB incompatibili con una singola pubblicazione')
        if completion is not None:
            instruction = actual['issues'][completion['id']]
            op = decode(words[instruction['pc']//4])['name']
            winner = 'mul' if op=='MUL' else ('lsu' if op in ('LW','SW') else 'alu')
            if sample[winner] or any(sample[u] and order.index(u)<order.index(winner) for u in order):
                raise ValueError('Stalli CDB incompatibili con la priorita dichiarata')
        occupancy += int(issued)-int(commit is not None)
        if flush: occupancy = 0
        if not 0 <= occupancy <= depth: raise ValueError('Occupazione ROB fuori intervallo')
    if metrics['no_issue'] != sum(metrics[k] for k in ('issue_stall','empty_cycles','flush_cycles','invalid_cycles')):
        raise ValueError('Classificazione dei cicli senza issue incoerente')
    clock = actual['measurement']['clock_ns']
    return {**metrics,'clock_ns':clock,'clock_budget_us':last*clock/1000,'metrics_source':'simulate.log [SAMPLE]'}


def verify(name, log, require_ooo=False):
    expected = execute(load_program(name)); actual = parse_log(log)
    if actual['run']['program'] != name or actual['complete']['program'] != name:
        raise ValueError('Log di un altro programma')
    if len(actual['trace']) != len(expected['trace']): raise ValueError('Numero commit diverso dal riferimento')
    for i, (a, e) in enumerate(zip(actual['trace'], expected['trace'])):
        keys = {'REG': ('rd','val'), 'OTHER': ('rd',), 'MEM': ('addr','val'),
                'BRANCH': (), 'FLUSH': ('target',)}
        if a['type'] != e['type'] or a['pc'] != e['pc'] or any(a[k] != e[k] for k in keys[e['type']]):
            raise ValueError(f'Commit {i+1} diverso: RTL={a}, atteso={e}')
    if [actual['regs'][i] for i in range(32)] != expected['regs']: raise ValueError('RF finale diverso')
    if [actual['mem'][a] for a in range(0,128,4)] != expected['mem']: raise ValueError('RAM finale diversa')
    # Ogni commit deve avere il suo completamento CDB, anche quando rd=0.
    completions = {}
    for c in actual['cdb']:
        if c['id'] in completions: raise ValueError('Pubblicazione CDB duplicata')
        completions[c['id']] = c['cycle']
    for a in actual['trace']:
        if a['id'] not in completions or completions[a['id']] >= a['cycle']:
            raise ValueError('Commit senza completamento precedente')
    if require_ooo:
        pairs = []
        for i, e in enumerate(expected['trace']):
            if e['op'] != 'MUL': continue
            older = actual['trace'][i]
            for younger in actual['trace'][i+1:]:
                if completions[younger['id']] < completions[older['id']]: pairs.append((older['pc'],younger['pc']))
        if not pairs: raise ValueError('Manca una istruzione giovane completata prima della MUL')
    cycles = actual['trace'][-1]['cycle']
    result = dict(program=name, commits=len(expected['trace']), cycles=cycles,
                  ipc=len(expected['trace'])/cycles, params=actual['run'], status='PASS')
    if actual['policy'] is not None:
        result.update(policy=actual['policy'],priority=POLICIES[actual['policy']])
    result.update(measured_performance(actual))
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--program', default='dot_product', choices=['dot_product', 'dep_test', 'lsu_deadlock', 'flush_store', 'isa_x0', 'stress', 'stress_ultra', 'bht_demo'],
                        help='Nome del programma da eseguire (default: dot_product)')
    parser.add_argument('-v', '--verbose', '--trace', '--step', action='store_true', dest='trace',
                        help='Mostra l\'esecuzione passo-passo istruzione per istruzione con i registri aggiornati')
    parser.add_argument('--log', type=Path, help='Log di simulazione RTL da verificare')
    args = parser.parse_args()
    if args.log is not None:
        result = verify(args.program, args.log)
        print(json.dumps(result, indent=2))
    else:
        print(f"=== SIMULAZIONE GOLDEN MODEL: {args.program} ===")
        expected = execute(load_program(args.program), trace_steps=args.trace)
        print(f"\nTotale istruzioni ritirate (commits): {len(expected['trace'])}")
        print("Stato finale registri non nulli:")
        for i, val in enumerate(expected['regs']):
            if val != 0:
                print(f"  x{i:2d} = {val} (0x{val & 0xffffffff:08x})")
        print("Stato finale memoria RAM non nulla:")
        for addr, val in enumerate(expected['mem']):
            if val != 0:
                print(f"  MEM[{addr:2d}] = {val} (0x{val & 0xffffffff:08x})")
        print("\n[OK] Esecuzione modello di riferimento completata con successo.")


if __name__ == '__main__':
    try: main()
    except (ValueError, OSError, subprocess.SubprocessError) as error:
        print(f'FAIL: {error}'); raise SystemExit(1)
