import argparse
import csv
import json
import re
import statistics
from collections import defaultdict
from datetime import datetime
from pathlib import Path


def ler(p):
    return json.loads(p.read_text(encoding='utf-8-sig'))


def data(s):
    return datetime.fromisoformat(s.replace('Z', '+00:00'))


def numero(d, *path):
    for key in path:
        if not isinstance(d, dict): return None
        d = d.get(key)
    return d if isinstance(d, (int, float)) and not isinstance(d, bool) else None


def diferenca(a, b):
    return b-a if a is not None and b is not None and b >= a else None


def nos(d):
    x=d.get('nosDistribuidor',[])
    if isinstance(x,dict): x=x.get('value',[])
    return {i.get('id'):i for i in x if isinstance(i,dict)} if isinstance(x,list) else {}


def mem_mib(s):
    t=s.split('/')[0].strip()
    m=re.fullmatch(r'([\d.,]+)\s*([KMGT]?i?B)',t,re.I)
    if not m: return None
    n=float(m.group(1).replace(',','.')); u=m.group(2).lower()
    return n*{'b':1/1048576,'kib':1/1024,'kb':1000/1048576,'mib':1,'mb':1000000/1048576,'gib':1024,'gb':1000000000/1048576,'tib':1048576,'tb':1000000000000/1048576}.get(u,0)


def carregar_stats(p, problemas):
    result=[]
    if not p.exists(): problemas.append(f'{p}: ficheiro em falta'); return result
    for n,line in enumerate(p.read_text(encoding='utf-8-sig').splitlines(),1):
        try:
            x=json.loads(line)
            if x.get('codigo') != 0: raise ValueError('recolha docker falhou: '+str(x.get('erro',x.get('linhas'))))
            inicio,fim=data(x['inicioUtc']),data(x['fimUtc'])
            if fim < inicio: raise ValueError('intervalo invertido')
            for raw in x['linhas']:
                c=json.loads(raw); nome=c['Name'].lower()
                if 'postgres' in nome: tipo='postgres'
                else:
                    match=re.search(r'(?:^|[-_])node([123])(?:[-_]|$)',nome)
                    tipo='node'+match.group(1) if match else None
                if tipo:
                    cpu=float(c['CPUPerc'].strip('%').replace(',','.'))
                    mem=mem_mib(c['MemUsage'])
                    result.append((inicio,fim,tipo,cpu,mem))
        except (ValueError,TypeError,KeyError,json.JSONDecodeError) as e:
            problemas.append(f'{p}:{n}: {e}')
    return result


def guardar(p,linhas):
    if not linhas: return
    campos=list(dict.fromkeys(k for r in linhas for k in r))
    with p.open('w',encoding='utf-8-sig',newline='') as f:
        w=csv.DictWriter(f,fieldnames=campos,delimiter=';');w.writeheader();w.writerows(linhas)


def main():
    ap=argparse.ArgumentParser(description='Analisa experiencia PPC a taxa de chegada fixa.')
    ap.add_argument('pasta',type=Path); ap.add_argument('--saida',type=Path)
    args=ap.parse_args()
    if not args.pasta.is_dir(): ap.error('Pasta nao existe: '+str(args.pasta))
    out=args.saida or args.pasta/'analise-700'; out.mkdir(parents=True,exist_ok=True)
    problemas=[];rows=[]; blocos=sorted(args.pasta.glob('ronda-*/**/bloco.json'))
    if not blocos: problemas.append('Nenhum bloco encontrado.')
    expected={'RR-1','H-1','H-2','H-4','H-8'}
    for i in range(1,4):
        for c in sorted(expected):
            if not (args.pasta/f'ronda-{i}'/c/'bloco.json').exists():problemas.append(f'Falta bloco ronda-{i}/{c}')
    for bp in blocos:
        d=bp.parent
        if d.name not in expected or not re.fullmatch(r'ronda-[1-3]',d.parent.name):continue
        try:bloco=ler(bp)
        except (ValueError,OSError) as e:problemas.append(f'{bp}: {e}');continue
        if not (d/'concluido.json').exists():problemas.append(f'{d}: falta concluido.json')
        stats=carregar_stats(d/'docker-stats.jsonl',problemas)
        for run in range(1,11):
            ps=[d/f'run-{run}-{x}.json' for x in ('before','k6','after')]
            faltam=[p.name for p in ps if not p.is_file()]
            if faltam:problemas.append(f'{d} run {run}: faltam {faltam}');continue
            try:
                a,k,b=map(ler,ps); m=k['metrics']; inicio,fim=data(a['instante']),data(b['instante'])
                row={'ronda':bloco.get('ronda'),'config':bloco.get('nome',d.name),'workers':bloco.get('configuracaoAtiva',{}).get('workers'),'run':run,'inicio_snapshot':a['instante'],'fim_snapshot':b['instante']}
                for nome,campo,label in [('http_reqs','count','http_respostas'),('http_reqs','rate','http_respostas_s'),('successful_requests','count','sucessos'),('successful_requests','rate','sucessos_s'),('http_req_failed','value','taxa_http_failed'),('http_req_duration','p(95)','p95_http_ms'),('successful_latency_ms','p(95)','p95_sucessos_ms'),('http_req_waiting','p(95)','p95_espera_resposta_ms'),('checks','fails','checks_falhados')]: row[label]=numero(m,nome,campo)
                row['dropped_iterations']=numero(m,'dropped_iterations','count') if 'dropped_iterations' in m else 0
                aa,bb=a.get('distribuidor',{}),b.get('distribuidor',{})
                for k2 in ('assignedRequests','rejectedRequests'):row['dist_'+k2]=diferenca(numero(aa,k2),numero(bb,k2))
                count=row['dist_assignedRequests']
                for k2,label in [('averageQueueWaitMs','dist_espera_media_ms'),('averageDecisionMs','dist_decisao_media_ms')]:
                    av,bv=numero(aa,k2),numero(bb,k2); ac,bc=numero(aa,'assignedRequests'),numero(bb,'assignedRequests')
                    val=((bv*bc-av*ac)/count if count and None not in (av,bv,ac,bc) else None)
                    row[label]=val if val is not None and val>=0 else None
                na,nb=nos(a),nos(b)
                for node in ('node1','node2','node3'):
                    row[node+'_atribuidos']=diferenca(numero(na.get(node,{}),'assignedRequests'),numero(nb.get(node,{}),'assignedRequests'))
                    for key in ('started','completed','rejected','queueWaitNanos','executionNanos'):
                        row[node+'_'+key]=diferenca(numero(a,node,'availability',key),numero(b,node,'availability',key))
                    done=row[node+'_completed']
                    for k2,label in [('queueWaitNanos','espera_ms'),('executionNanos','execucao_ms')]:
                        v=row[node+'_'+k2];row[node+'_'+label]=v/done/1e6 if v is not None and done else None
                avisos=[]
                for tipo in ('node1','node2','node3','postgres'):
                    selecionadas=[x for x in stats if x[2]==tipo and x[0]>=inicio and x[1]<=fim]
                    cp=[x[3] for x in selecionadas]; mem=[x[4] for x in selecionadas if x[4] is not None]
                    row[tipo+'_stats_amostras']=len(cp); row[tipo+'_cpu_percent_media']=statistics.mean(cp) if cp else None;row[tipo+'_cpu_percent_max']=max(cp) if cp else None;row[tipo+'_mem_mib_media']=statistics.mean(mem) if mem else None
                    if len(cp)<2:avisos.append(tipo+': menos de 2 amostras')
                for k2 in ('http_respostas','sucessos','http_respostas_s','sucessos_s','taxa_http_failed','p95_http_ms'):
                    if row[k2] is None:avisos.append(k2+': metrica em falta')
                if row['dropped_iterations']>0:avisos.append('iteracoes nao iniciadas')
                row['avisos']=' | '.join(avisos); rows.append(row)
            except (OSError,ValueError,TypeError,KeyError) as e:problemas.append(f'{d} run {run}: {e}')
    guardar(out/'runs.csv',rows)
    campos=['http_respostas_s','sucessos_s','http_respostas','sucessos','taxa_http_failed','dropped_iterations','p95_http_ms','p95_sucessos_ms','p95_espera_resposta_ms','dist_espera_media_ms','dist_decisao_media_ms','dist_rejectedRequests']+[f'{n}_{s}' for n in ('node1','node2','node3') for s in ('atribuidos','completed','rejected','espera_ms','execucao_ms','cpu_percent_media','cpu_percent_max','mem_mib_media','stats_amostras')]+[f'postgres_{s}' for s in ('cpu_percent_media','cpu_percent_max','mem_mib_media','stats_amostras')]
    for fn,keys in [('resumo_configuracao.csv',('config','workers')),('resumo_ronda.csv',('ronda','config','workers'))]:
        grupos=defaultdict(list)
        for r in rows:grupos[tuple(r[k] for k in keys)].append(r)
        saida=[]
        for key,rs in sorted(grupos.items(),key=lambda x:str(x[0])):
            r=dict(zip(keys,key));r['runs']=len(rs);r['runs_com_avisos']=sum(bool(x['avisos']) for x in rs)
            for campo in campos:
                vals=[x[campo] for x in rs if x.get(campo) is not None];r[campo+'_n']=len(vals)
                for nome,func in [('media',statistics.mean),('mediana',statistics.median),('min',min),('max',max)]:r[campo+'_'+nome]=func(vals) if vals else None
            saida.append(r)
        guardar(out/fn,saida)
    (out/'problemas.txt').write_text('\n'.join(problemas) if problemas else 'Nenhum problema de leitura detetado.\n',encoding='utf-8')
    (out/'LEIA-ME.txt').write_text('Amostras docker inteiramente entre snapshots before e after: intervalo pode incluir tempo alem dos 45s. CPU docker: 100% equivale aproximadamente a um CPU, nao a percentagem do limite. Medias do distribuidor e dos nos estimadas por diferencas acumuladas; tarefas em curso podem distorce-las. completed inclui tarefas com excecao. Resumo p95: media/mediana dos p95 de cada run, nao p95 combinado. HTTP rate pode incluir periodo de escoamento. Missing dropped_iterations significa contador nao emitido, assumido zero. Iteracoes nao iniciadas e falhas sao resultados de sobrecarga, nao necessariamente falha do teste.\n',encoding='utf-8')
    print(f'Runs analisadas: {len(rows)} / 150 | Runs com avisos: {sum(bool(r["avisos"]) for r in rows)} | Problemas: {len(problemas)}')
    print('Resultados em:',out)
    print('Consulta problemas.txt, LEIA-ME.txt e a coluna avisos de runs.csv.')
    if not rows:raise SystemExit(1)

if __name__=='__main__':main()
