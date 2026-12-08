import csv
import json
import statistics
import sys
from pathlib import Path


def ler_json(caminho):
    with caminho.open("r", encoding="utf-8-sig") as ficheiro:
        return json.load(ficheiro)


def numero(valor):
    return float(valor) if valor is not None else None


def media(valores):
    validos = [valor for valor in valores if valor is not None]
    return statistics.mean(validos) if validos else None


def arredondar(valor):
    return round(valor, 3) if valor is not None else ""


def analisar_run(no, ficheiro_k6):
    nome = ficheiro_k6.name.replace("-k6.json", "")
    antes = ler_json(ficheiro_k6.parent / f"{nome}-before.json")
    depois = ler_json(ficheiro_k6.parent / f"{nome}-after.json")
    metricas = ler_json(ficheiro_k6)["metrics"]

    a = antes["availability"]
    d = depois["availability"]

    iniciados = int(d["started"]) - int(a["started"])
    terminados = int(d["completed"]) - int(a["completed"])
    rejeitados = int(d["rejected"]) - int(a["rejected"])
    espera_ns = int(d["queueWaitNanos"]) - int(a["queueWaitNanos"])
    execucao_ns = int(d["executionNanos"]) - int(a["executionNanos"])

    if min(iniciados, terminados, rejeitados, espera_ns, execucao_ns) < 0:
        raise ValueError("Contadores diminuíram; o nó pode ter reiniciado.")

    espera_ms = espera_ns / iniciados / 1_000_000 if iniciados else None
    execucao_ms = (
        execucao_ns / terminados / 1_000_000 if terminados else None
    )

    http = metricas["http_req_duration"]
    falhas = metricas.get("http_req_failed", {})

    return {
        "no": no,
        "run": int(nome.split("-")[1]),
        "pedidos_s": numero(metricas["http_reqs"].get("rate")),
        "http_media_ms": numero(http.get("avg")),
        "http_p95_ms": numero(http.get("p(95)")),
        "taxa_http_failed": numero(falhas.get("value")),
        "no_iniciados": iniciados,
        "no_terminados": terminados,
        "no_rejeitados": rejeitados,
        "no_espera_media_ms": espera_ms,
        "no_execucao_media_ms": execucao_ms,
    }


def escrever_csv(caminho, linhas):
    if not linhas:
        return

    with caminho.open("w", encoding="utf-8-sig", newline="") as ficheiro:
        escritor = csv.DictWriter(
            ficheiro,
            fieldnames=linhas[0].keys(),
            delimiter=";",
        )
        escritor.writeheader()
        escritor.writerows(linhas)


def main():
    if len(sys.argv) != 2:
        print("Uso: python analisar_calibracao_fisicos.py CAMINHO_DA_SERIE")
        sys.exit(1)

    pasta = Path(sys.argv[1])

    if not pasta.is_dir():
        print(f"Pasta não encontrada: {pasta}")
        sys.exit(1)

    saida = pasta / "analise-calibracao"
    saida.mkdir(exist_ok=True)

    runs = []
    problemas = []

    for nome_no in ("node1", "node2", "node3"):
        pasta_no = pasta / nome_no

        for ficheiro in sorted(pasta_no.glob("run-*-k6.json")):
            try:
                runs.append(analisar_run(nome_no, ficheiro))
            except (OSError, ValueError, KeyError, TypeError) as erro:
                problemas.append(f"{ficheiro}: {erro}")

    if not runs:
        print("Não foi possível analisar nenhuma run.")
        for problema in problemas:
            print(problema)
        sys.exit(1)

    runs.sort(key=lambda linha: (linha["no"], linha["run"]))

    resumo = []

    for nome_no in ("node1", "node2", "node3"):
        linhas = [linha for linha in runs if linha["no"] == nome_no]
        if not linhas:
            continue

        taxas = [
            linha["pedidos_s"] for linha in linhas
            if linha["pedidos_s"] is not None
        ]

        resumo.append({
            "no": nome_no,
            "runs": len(linhas),
            "pedidos_s_media": arredondar(media(taxas)),
            "pedidos_s_mediana": arredondar(
                statistics.median(taxas) if taxas else None
            ),
            "http_media_ms_media": arredondar(
                media([linha["http_media_ms"] for linha in linhas])
            ),
            "http_p95_ms_media": arredondar(
                media([linha["http_p95_ms"] for linha in linhas])
            ),
            "no_espera_media_ms": arredondar(
                media([linha["no_espera_media_ms"] for linha in linhas])
            ),
            "no_execucao_media_ms": arredondar(
                media([linha["no_execucao_media_ms"] for linha in linhas])
            ),
            "no_rejeitados_total": sum(
                linha["no_rejeitados"] for linha in linhas
            ),
            "taxa_http_failed_media": arredondar(
                media([linha["taxa_http_failed"] for linha in linhas])
            ),
        })

    escrever_csv(saida / "runs.csv", runs)
    escrever_csv(saida / "resumo.csv", resumo)

    with (saida / "problemas.txt").open("w", encoding="utf-8") as ficheiro:
        ficheiro.write("\n".join(problemas) if problemas else "Sem problemas.\n")

    print(f"Runs analisadas: {len(runs)} | Problemas: {len(problemas)}")
    for linha in resumo:
        print(
            f"{linha['no']}: {linha['runs']} runs | "
            f"{linha['pedidos_s_mediana']} pedidos/s (mediana) | "
            f"espera {linha['no_espera_media_ms']} ms | "
            f"execução {linha['no_execucao_media_ms']} ms"
        )

    print(f"Resultados em: {saida}")


if __name__ == "__main__":
    main()