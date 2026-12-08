import argparse
import csv
import json
import re
import statistics
from collections import defaultdict
from pathlib import Path


def ler(p):
    with p.open(encoding='utf-8-sig') as f:
        return json.load(f)


def metrica(m, nome, campo, zero_se_ausente=False):
    item = m.get(nome)
    if item is None:
        return 0 if zero_se_ausente else None
    if not isinstance(item, dict):
        return None
    valor = item.get(campo)
    return valor if isinstance(valor, (int, float)) and not isinstance(valor, bool) else None


def guardar(path, rows):
    if not rows:
        return
    campos = list(dict.fromkeys(k for row in rows for k in row))
    with path.open('w', encoding='utf-8-sig', newline='') as f:
        w = csv.DictWriter(f, fieldnames=campos, delimiter=';')
        w.writeheader()
        w.writerows(rows)


def main():
    parser = argparse.ArgumentParser(description='Analisa resultados PPC de carga mista 90/10.')
    parser.add_argument('pasta', type=Path, help='Pasta exata da experiencia')
    parser.add_argument('--saida', type=Path, help='Pasta para os resumos; por defeito, analise-90-10 dentro da experiencia')
    args = parser.parse_args()
    if not args.pasta.is_dir():
        parser.error('Pasta inexistente: ' + str(args.pasta))
    saida = args.saida or args.pasta / 'analise-90-10'
    saida.mkdir(parents=True, exist_ok=True)
    problemas, rows = [], []
    blocos = sorted(args.pasta.glob('ronda-*/**/bloco.json'))
    if not blocos:
        problemas.append('Nenhum bloco.json encontrado.')
    esperados = {'RR-1', 'H-1', 'H-2', 'H-4', 'H-8'}
    for ronda in range(1, 4):
        for config in sorted(esperados):
            caminho = args.pasta / f'ronda-{ronda}' / config
            if not (caminho / 'bloco.json').is_file():
                problemas.append(f'{caminho}: falta bloco.json')
    for bp in blocos:
        d = bp.parent
        if d.name not in esperados or not re.fullmatch(r'ronda-[1-3]', d.parent.name):
            continue
        try:
            b = ler(bp)
        except (ValueError, OSError) as e:
            problemas.append(f'{bp}: {e}')
            continue
        if not (d / 'concluido.json').exists():
            problemas.append(f'{d}: falta concluido.json')
        for n in range(1, 11):
            arquivos = [d / f'run-{n}-{s}.json' for s in ('before', 'k6', 'after')]
            faltam = [x.name for x in arquivos if not x.is_file()]
            if faltam:
                problemas.append(f'{d}, run {n}: faltam {", ".join(faltam)}')
                continue
            try:
                before, k6, after = [ler(p) for p in arquivos]
                m = k6['metrics']
                if not isinstance(m, dict):
                    raise ValueError('metrics nao e objeto')
                row = {'ronda': b.get('ronda'), 'config': b.get('nome', d.name), 'workers': b.get('configuracaoAtiva', {}).get('workers'), 'run': n}
                for name in ('consultas_tentadas', 'consultas_ok', 'reservas_tentadas', 'reservas_criadas', 'reservas_conflito', 'reservas_outros_erros'):
                    row[name] = metrica(m, name, 'count', zero_se_ausente=name in ('consultas_ok', 'reservas_criadas', 'reservas_conflito', 'reservas_outros_erros'))
                for nome, campo, chave in [('http_reqs','rate','pedidos_s'),('http_req_duration','p(95)','p95_http_ms'),('consulta_sucesso_ms','p(95)','p95_consultas_ok_ms'),('reserva_sucesso_ms','p(95)','p95_reservas_criadas_ms'),('http_req_failed','value','taxa_http_failed'),('checks','fails','checks_falhados')]:
                    row[chave] = metrica(m,nome,campo)
                ct, rt = row['consultas_tentadas'], row['reservas_tentadas']
                row['percentagem_consultas'] = 100 * ct / (ct + rt) if ct is not None and rt is not None and ct + rt else None
                for campo in ('assignedRequests','rejectedRequests'):
                    a = before.get('distribuidor', {}).get(campo)
                    z = after.get('distribuidor', {}).get(campo)
                    row['distribuidor_'+campo] = z-a if isinstance(a,(int,float)) and isinstance(z,(int,float)) and z>=a else None
                avisos = []
                if ct is None or rt is None: avisos.append('faltam contadores de tentativas')
                if row['reservas_outros_erros']: avisos.append('erros de reserva')
                if row['checks_falhados']: avisos.append('checks falhados')
                if row['distribuidor_rejectedRequests']: avisos.append('rejeicoes distribuidor')
                if rt is not None and sum(row[x] for x in ('reservas_criadas','reservas_conflito','reservas_outros_erros') if row[x] is not None) != rt: avisos.append('totais de reservas nao coincidem')
                if ct is not None and row['consultas_ok'] != ct: avisos.append('consultas sem sucesso')
                row['avisos'] = ' | '.join(avisos)
                rows.append(row)
            except (OSError, ValueError, KeyError, TypeError) as e:
                problemas.append(f'{d}, run {n}: {e}')
    guardar(saida / 'runs.csv', rows)
    campos = ('pedidos_s','p95_http_ms','p95_consultas_ok_ms','p95_reservas_criadas_ms','consultas_tentadas','consultas_ok','reservas_tentadas','reservas_criadas','reservas_conflito','reservas_outros_erros','percentagem_consultas','taxa_http_failed','checks_falhados','distribuidor_rejectedRequests')
    for filename, keys in [('resumo_configuracao.csv',('config','workers')),('resumo_ronda.csv',('ronda','config','workers'))]:
        grupos=defaultdict(list)
        for row in rows: grupos[tuple(row[k] for k in keys)].append(row)
        resumo=[]
        for grupo, items in sorted(grupos.items(), key=lambda x: str(x[0])):
            r=dict(zip(keys,grupo)); r['runs']=len(items); r['runs_com_avisos']=sum(bool(i['avisos']) for i in items)
            for k in campos:
                vals=[i[k] for i in items if i[k] is not None]
                r[k+'_n']=len(vals)
                for nome, fn in [('media',statistics.mean),('mediana',statistics.median),('min',min),('max',max)]:
                    r[k+'_'+nome]=fn(vals) if vals else None
            resumo.append(r)
        guardar(saida / filename,resumo)
    (saida / 'problemas.txt').write_text('\n'.join(problemas) if problemas else 'Nenhum ficheiro esperado em falta ou erro de leitura.\n', encoding='utf-8')
    print(f'Runs analisadas: {len(rows)} / 150 | Runs com avisos: {sum(bool(r["avisos"]) for r in rows)} | Problemas: {len(problemas)}')
    print('Resultados em:', saida)
    print('Nota: http_req_failed pode incluir reservas 409; os p95 do resumo sao medias dos p95 de cada run.')
    if problemas: print('Ver problemas.txt.')
    if not rows: raise SystemExit(1)

if __name__ == '__main__':
    main()
