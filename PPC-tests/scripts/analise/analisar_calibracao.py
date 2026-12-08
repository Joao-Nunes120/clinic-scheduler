import argparse
import csv
import json
import math
import statistics
import sys
from pathlib import Path


NOS = ('node1', 'node2', 'node3')
TOTAL_RUNS = 30

COLUNAS = (
    'No',
    'Runs',
    'Mediana (ped/s)',
    'Media (ped/s)',
    'Desvio padrao (ped/s)',
    'Minimo (ped/s)',
    'Maximo (ped/s)',
    'Runs com falhas'
)


def analisar_no(pasta_base, nome_no):
    pasta_no = pasta_base / nome_no
    debitos = []
    runs_com_falhas = 0

    for run in range(1, TOTAL_RUNS + 1):
        ficheiro = pasta_no / f'run-{run}-k6.json'

        if not ficheiro.is_file():
            raise FileNotFoundError(f'Falta o ficheiro: {ficheiro}')

        with ficheiro.open(encoding='utf-8-sig') as f:
            dados = json.load(f)

        try:
            debito = dados['metrics']['http_reqs']['rate']
            taxa_falhas = dados['metrics']['http_req_failed']['value']
        except (KeyError, TypeError) as e:
            raise ValueError(f'Faltam metricas no ficheiro: {ficheiro}') from e

        if (
            not isinstance(debito, (int, float))
            or isinstance(debito, bool)
            or not math.isfinite(debito)
            or not isinstance(taxa_falhas, (int, float))
            or isinstance(taxa_falhas, bool)
            or not math.isfinite(taxa_falhas)
        ):
            raise ValueError(f'Metricas invalidas no ficheiro: {ficheiro}')

        debitos.append(debito)

        if taxa_falhas > 0:
            runs_com_falhas += 1

    return {
        'No': nome_no,
        'Runs': len(debitos),
        'Mediana (ped/s)': round(statistics.median(debitos), 2),
        'Media (ped/s)': round(statistics.mean(debitos), 2),
        'Desvio padrao (ped/s)': round(statistics.stdev(debitos), 2),
        'Minimo (ped/s)': round(min(debitos), 2),
        'Maximo (ped/s)': round(max(debitos), 2),
        'Runs com falhas': runs_com_falhas
    }


def guardar_csv(resultados, caminho):
    with caminho.open('w', newline='', encoding='utf-8-sig') as f:
        escritor = csv.DictWriter(f, fieldnames=COLUNAS)
        escritor.writeheader()
        escritor.writerows(resultados)


def guardar_markdown(resultados, caminho):
    linhas = [
        '# Calibração dos nós',
        '',
        (
            'Cada nó foi medido diretamente com 8 VUs, em 30 runs de '
            '45 segundos, após 2 minutos de aquecimento.'
        ),
        '',
        (
            '| Nó | Runs | Mediana (ped/s) | Média (ped/s) | '
            'Desvio padrão (ped/s) | Mínimo (ped/s) | '
            'Máximo (ped/s) | Runs com falhas |'
        ),
        '|---|---:|---:|---:|---:|---:|---:|---:|'
    ]

    for r in resultados:
        linhas.append(
            f"| {r['No']} "
            f"| {r['Runs']} "
            f"| {r['Mediana (ped/s)']} "
            f"| {r['Media (ped/s)']} "
            f"| {r['Desvio padrao (ped/s)']} "
            f"| {r['Minimo (ped/s)']} "
            f"| {r['Maximo (ped/s)']} "
            f"| {r['Runs com falhas']} |"
        )

    caminho.write_text('\n'.join(linhas) + '\n', encoding='utf-8')


def main():
    # O script está em PPC-tests/scripts/analise.
    pasta_testes = Path(__file__).resolve().parents[2]

    parser = argparse.ArgumentParser(
        description='Analisa os resultados da calibracao dos nos.'
    )

    parser.add_argument(
        'pasta',
        nargs='?',
        type=Path,
        default=pasta_testes / 'resultados' / '01-calibracao-nos',
        help='Pasta que contem node1, node2 e node3.'
    )

    args = parser.parse_args()
    pasta_base = args.pasta

    if not pasta_base.is_dir():
        parser.error(f'Pasta inexistente: {pasta_base}')

    try:
        resultados = [
            analisar_no(pasta_base, nome_no)
            for nome_no in NOS
        ]

        csv_resultado = pasta_base / 'resumo-calibracao.csv'
        md_resultado = pasta_base / 'resumo-calibracao.md'

        guardar_csv(resultados, csv_resultado)
        guardar_markdown(resultados, md_resultado)

        print('\nResultados:')

        for resultado in resultados:
            print(
                f"\n{resultado['No']}: "
                f"media={resultado['Media (ped/s)']} ped/s; "
                f"mediana={resultado['Mediana (ped/s)']} ped/s; "
                f"desvio padrao={resultado['Desvio padrao (ped/s)']} ped/s; "
                f"minimo={resultado['Minimo (ped/s)']} ped/s; "
                f"maximo={resultado['Maximo (ped/s)']} ped/s; "
                f"runs com falhas={resultado['Runs com falhas']}"
            )

        print(f'\nFicheiros guardados:\n{csv_resultado}\n{md_resultado}')
        return 0

    except (OSError, ValueError, json.JSONDecodeError) as e:
        print(f'\nErro: {e}', file=sys.stderr)
        return 1


if __name__ == '__main__':
    sys.exit(main())