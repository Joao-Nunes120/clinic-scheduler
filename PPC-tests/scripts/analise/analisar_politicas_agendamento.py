import argparse
import csv
import json
import re
import statistics
from collections import defaultdict
from pathlib import Path


def ler(path):
    with path.open(encoding='utf-8-sig') as f:
        return json.load(f)


def numero(obj, *keys):
    for key in keys:
        if not isinstance(obj, dict) or key not in obj:
            return None

        obj = obj[key]

    if isinstance(obj, (int, float)) and not isinstance(obj, bool):
        return obj

    return None


def media_no_intervalo(before, after, campo_media):
    """
    Estima a média durante a run a partir das médias e contagens acumuladas.
    Devolve None se não houver dados válidos para calcular.
    """
    contagem_antes = numero(
        before, 'distribuidor', 'assignedRequests'
    )
    contagem_depois = numero(
        after, 'distribuidor', 'assignedRequests'
    )

    media_antes = numero(
        before, 'distribuidor', campo_media
    )
    media_depois = numero(
        after, 'distribuidor', campo_media
    )

    valores = (
        contagem_antes,
        contagem_depois,
        media_antes,
        media_depois
    )

    if any(valor is None for valor in valores):
        return None

    diferenca_contagem = contagem_depois - contagem_antes

    if diferenca_contagem <= 0:
        return None

    total_antes = contagem_antes * media_antes
    total_depois = contagem_depois * media_depois
    diferenca_total = total_depois - total_antes

    if diferenca_total < 0:
        return None

    return diferenca_total / diferenca_contagem


def main():
    parser = argparse.ArgumentParser(
        description=(
            'Analisa ficheiros k6 e snapshots before/after '
            'de experiencias PPC.'
        )
    )

    # O script está em PPC-tests/scripts/analise.
    pasta_testes = Path(__file__).resolve().parents[2]

    parser.add_argument(
        'pasta',
        nargs='?',
        type=Path,
        default=(
            pasta_testes
            / 'resultados'
            / '02-politicas-threads'
            / 'experiencia-20261205-232738'
        ),
        help=(
            'Pasta da experiencia '
            '(por defeito: experiencia-20261205-232738)'
        )
    )

    parser.add_argument(
        '--saida',
        type=Path,
        help='Pasta para os CSV (por defeito: pasta da experiencia)'
    )

    args = parser.parse_args()

    if not args.pasta.is_dir():
        parser.error('Pasta da experiencia inexistente: ' + str(args.pasta))

    saida = args.saida or args.pasta
    saida.mkdir(parents=True, exist_ok=True)

    rows = []
    problemas = []

    blocos = list(args.pasta.rglob('bloco.json'))

    for bloco_path in sorted(blocos):
        try:
            bloco = ler(bloco_path)
        except (OSError, ValueError) as e:
            problemas.append(f'{bloco_path}: bloco invalido: {e}')
            continue

        diretorio = bloco_path.parent
        runs = set()

        for ficheiro in diretorio.glob('run-*.json'):
            correspondencia = re.fullmatch(
                r'run-(\d+)-(?:before|k6|after)\.json',
                ficheiro.name
            )

            if correspondencia:
                runs.add(int(correspondencia.group(1)))

        if not runs:
            problemas.append(f'{diretorio}: nenhuma run encontrada')

        if not (diretorio / 'concluido.json').exists():
            problemas.append(f'{diretorio}: falta concluido.json')

        for run in sorted(runs):
            ficheiros = [
                diretorio / f'run-{run}-{tipo}.json'
                for tipo in ('before', 'k6', 'after')
            ]

            em_falta = [
                ficheiro.name
                for ficheiro in ficheiros
                if not ficheiro.exists()
            ]

            if em_falta:
                problemas.append(
                    f'{diretorio}, run {run}: '
                    f'faltam {", ".join(em_falta)}'
                )
                continue

            try:
                before, k6, after = map(ler, ficheiros)
                metrics = k6['metrics']

                row = {
                    'ronda': bloco.get('ronda'),
                    'config': bloco.get('nome', diretorio.name),
                    'policy': bloco.get(
                        'configuracaoAtiva', {}
                    ).get('policy'),
                    'workers': bloco.get(
                        'configuracaoAtiva', {}
                    ).get('workers'),
                    'run': run,
                    'http_reqs': numero(
                        metrics, 'http_reqs', 'count'
                    ),
                    'http_reqs_por_s': numero(
                        metrics, 'http_reqs', 'rate'
                    ),
                    'sucessos': numero(
                        metrics, 'successful_requests', 'count'
                    ),
                    'sucessos_por_s': numero(
                        metrics, 'successful_requests', 'rate'
                    ),
                    'p95_http_ms': numero(
                        metrics, 'http_req_duration', 'p(95)'
                    ),
                    'p95_sucessos_ms': numero(
                        metrics, 'successful_latency_ms', 'p(95)'
                    ),
                    'taxa_http_failed': numero(
                        metrics, 'http_req_failed', 'value'
                    ),
                    'checks_falhados': numero(
                        metrics, 'checks', 'fails'
                    )
                }

                # Estimativas a partir das médias acumuladas nos snapshots.
                row['distribuidor_espera_media_ms'] = media_no_intervalo(
                    before,
                    after,
                    'averageQueueWaitMs'
                )

                row['distribuidor_decisao_media_ms'] = media_no_intervalo(
                    before,
                    after,
                    'averageDecisionMs'
                )

                avisos = []

                if row['distribuidor_espera_media_ms'] is None:
                    avisos.append(
                        'nao foi possivel estimar espera media do distribuidor'
                    )

                if row['distribuidor_decisao_media_ms'] is None:
                    avisos.append(
                        'nao foi possivel estimar tempo medio de decisao'
                    )

                def delta(label, valor_antes, valor_depois):
                    if valor_antes is None or valor_depois is None:
                        avisos.append(label + ': campo em falta')
                        return None

                    resultado = valor_depois - valor_antes

                    if resultado < 0:
                        avisos.append(
                            label + ': contador diminuiu (possivel reinicio)'
                        )
                        return None

                    return resultado

                for campo in ('assignedRequests', 'rejectedRequests'):
                    row['distribuidor_' + campo] = delta(
                        'distribuidor.' + campo,
                        numero(before, 'distribuidor', campo),
                        numero(after, 'distribuidor', campo)
                    )

                for node in ('node1', 'node2', 'node3'):

                    def no_dist(snapshot):
                        nodes = snapshot.get('nosDistribuidor', {})

                        if isinstance(nodes, dict):
                            nodes = nodes.get('value', [])

                        if not isinstance(nodes, list):
                            return {}

                        return next(
                            (
                                item for item in nodes
                                if isinstance(item, dict)
                                and item.get('id') == node
                            ),
                            {}
                        )

                    row[node + '_atribuidos'] = delta(
                        node + '.atribuidos',
                        numero(no_dist(before), 'assignedRequests'),
                        numero(no_dist(after), 'assignedRequests')
                    )

                    for tipo in ('availability', 'booking'):
                        prefixo = node + '_' + tipo + '_'

                        for campo in (
                            'started',
                            'completed',
                            'rejected',
                            'queueWaitNanos',
                            'executionNanos'
                        ):
                            row[prefixo + campo] = delta(
                                prefixo + campo,
                                numero(before, node, tipo, campo),
                                numero(after, node, tipo, campo)
                            )

                        completados = row[prefixo + 'completed']

                        for campo, nome in (
                            ('queueWaitNanos', 'espera_media_ms'),
                            ('executionNanos', 'execucao_media_ms')
                        ):
                            valor = row[prefixo + campo]

                            row[prefixo + nome] = (
                                valor / completados / 1e6
                                if valor is not None and completados
                                else None
                            )

                    for momento, snapshot in (
                        ('antes', before),
                        ('depois', after)
                    ):
                        row[node + '_fila_' + momento] = numero(
                            snapshot, node, 'queuedRequests'
                        )

                if (
                    row['taxa_http_failed'] is not None
                    and row['taxa_http_failed'] > 0
                ):
                    avisos.append('houve pedidos HTTP falhados')

                if (
                    row['checks_falhados'] is not None
                    and row['checks_falhados'] > 0
                ):
                    avisos.append('houve checks falhados')

                if (
                    row['distribuidor_rejectedRequests'] is not None
                    and row['distribuidor_rejectedRequests'] > 0
                ):
                    avisos.append('houve rejeicoes no distribuidor')

                if any(
                    row.get(n + '_' + tipo + '_rejected', 0)
                    not in (0, None)
                    for n in ('node1', 'node2', 'node3')
                    for tipo in ('availability', 'booking')
                ):
                    avisos.append('houve rejeicoes num no')

                if any(
                    row.get(n + '_fila_' + momento, 0)
                    not in (0, None)
                    for n in ('node1', 'node2', 'node3')
                    for momento in ('antes', 'depois')
                ):
                    avisos.append('fila de no nao vazia num snapshot')

                for campo in (
                    'http_reqs',
                    'http_reqs_por_s',
                    'sucessos',
                    'sucessos_por_s',
                    'p95_http_ms',
                    'p95_sucessos_ms',
                    'taxa_http_failed',
                    'checks_falhados'
                ):
                    if row[campo] is None:
                        avisos.append(campo + ': metrica em falta')

                row['avisos'] = ' | '.join(avisos)
                rows.append(row)

            except (OSError, ValueError, KeyError, TypeError) as e:
                problemas.append(
                    f'{diretorio}, run {run}: erro ao ler: {e}'
                )

    if not blocos:
        problemas.append('Nao foram encontrados ficheiros bloco.json.')

    if rows:
        with (saida / 'runs.csv').open(
            'w', newline='', encoding='utf-8-sig'
        ) as f:
            escritor = csv.DictWriter(
                f,
                fieldnames=list(rows[0]),
                delimiter=';'
            )
            escritor.writeheader()
            escritor.writerows(rows)

        metricas = (
            'http_reqs_por_s',
            'sucessos_por_s',
            'p95_http_ms',
            'p95_sucessos_ms',
            'taxa_http_failed',
            'checks_falhados',
            'distribuidor_rejectedRequests',
            'distribuidor_espera_media_ms',
            'distribuidor_decisao_media_ms'
        )

        resumos = (
            (
                'resumo_configuracao.csv',
                ('config', 'policy', 'workers')
            ),
            (
                'resumo_ronda.csv',
                ('ronda', 'config', 'policy', 'workers')
            )
        )

        for nome_ficheiro, chaves_grupo in resumos:
            grupos = defaultdict(list)

            for row in rows:
                chave = tuple(row[chave] for chave in chaves_grupo)
                grupos[chave].append(row)

            resumo = []

            for chave, items in sorted(
                grupos.items(),
                key=lambda item: str(item[0])
            ):
                resultado = dict(zip(chaves_grupo, chave))
                resultado['runs'] = len(items)
                resultado['runs_com_avisos'] = sum(
                    bool(item['avisos']) for item in items
                )

                for metrica in metricas:
                    valores = [
                        item[metrica]
                        for item in items
                        if item[metrica] is not None
                    ]

                    resultado[metrica + '_n'] = len(valores)

                    resultado[metrica + '_media'] = (
                        statistics.mean(valores) if valores else None
                    )

                    resultado[metrica + '_mediana'] = (
                        statistics.median(valores) if valores else None
                    )

                    resultado[metrica + '_min'] = (
                        min(valores) if valores else None
                    )

                    resultado[metrica + '_max'] = (
                        max(valores) if valores else None
                    )

                resumo.append(resultado)

            with (saida / nome_ficheiro).open(
                'w', newline='', encoding='utf-8-sig'
            ) as f:
                escritor = csv.DictWriter(
                    f,
                    fieldnames=list(resumo[0]),
                    delimiter=';'
                )
                escritor.writeheader()
                escritor.writerows(resumo)

    with (saida / 'problemas.txt').open(
        'w', encoding='utf-8'
    ) as f:
        if problemas:
            f.write('\n'.join(problemas))
        else:
            f.write(
                'Nenhum problema de leitura ou ficheiro em falta detetado.\n'
            )

    runs_com_avisos = sum(bool(row['avisos']) for row in rows)

    print(
        f'Blocos: {len(blocos)} | '
        f'Runs analisadas: {len(rows)} | '
        f'Runs com avisos: {runs_com_avisos} | '
        f'Problemas de leitura: {len(problemas)}'
    )

    print('Resultados em:', saida)
    print('Consulta problemas.txt e a coluna avisos de runs.csv.')

    print(
        'As medias do distribuidor sao estimadas a partir de snapshots '
        'acumulados e podem ter pequenas inconsistencias.'
    )
    
    print(
        'As medias de tempos dos nos usam diferencas acumuladas / '
        'completados; snapshots com tarefas em curso podem distorce-las.'
    )

    if not rows:
        raise SystemExit(1)


if __name__ == '__main__':
    main()