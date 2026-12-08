$ErrorActionPreference = 'Stop'

# O script está em PPC-tests\scripts\analise.
$pastaTestes = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$base = Join-Path $pastaTestes 'resultados\01-calibracao-nos'

$resultados = foreach ($nomeNo in 'node1', 'node2', 'node3') {
    $pastaNo = Join-Path $base $nomeNo
    $debitos = @()
    $runsComFalhas = 0

    foreach ($run in 1..30) {
        $ficheiro = Join-Path $pastaNo "run-$run-k6.json"

        if (-not (Test-Path -LiteralPath $ficheiro -PathType Leaf)) {
            throw "Falta o ficheiro: $ficheiro"
        }

        $dados = Get-Content -LiteralPath $ficheiro -Raw | ConvertFrom-Json

        if ($null -eq $dados.metrics.http_reqs.rate -or
            $null -eq $dados.metrics.http_req_failed.value) {
            throw "Faltam metricas no ficheiro: $ficheiro"
        }

        $debitos += [double]$dados.metrics.http_reqs.rate

        if ([double]$dados.metrics.http_req_failed.value -gt 0) {
            $runsComFalhas++
        }
    }

    $ordenados = @($debitos | Sort-Object)
    $mediana = ($ordenados[14] + $ordenados[15]) / 2
    $media = ($debitos | Measure-Object -Average).Average

    $somaQuadrados = 0.0
    foreach ($valor in $debitos) {
        $somaQuadrados += [math]::Pow($valor - $media, 2)
    }

    $desvioPadrao = [math]::Sqrt(
        $somaQuadrados / ($debitos.Count - 1)
    )

    [pscustomobject]@{
        No = $nomeNo
        Runs = $debitos.Count
        'Mediana (ped/s)' = [math]::Round($mediana, 2)
        'Media (ped/s)' = [math]::Round($media, 2)
        'Desvio padrao (ped/s)' = [math]::Round($desvioPadrao, 2)
        'Minimo (ped/s)' = [math]::Round($ordenados[0], 2)
        'Maximo (ped/s)' = [math]::Round($ordenados[29], 2)
        'Runs com falhas' = $runsComFalhas
    }
}

# Guardar CSV para análise e gráficos.
$csv = Join-Path $base 'resumo-calibracao.csv'
$resultados | Export-Csv -LiteralPath $csv -NoTypeInformation -Encoding UTF8

# Guardar Markdown para visualização no VS Code.
$md = Join-Path $base 'resumo-calibracao.md'

$linhas = @(
    '# Calibração dos nós'
    ''
    'Cada nó foi medido diretamente com 8 VUs, em 30 runs de 45 segundos, após 2 minutos de aquecimento.'
    ''
    '| Nó | Runs | Mediana (ped/s) | Média (ped/s) | Desvio padrão (ped/s) | Mínimo (ped/s) | Máximo (ped/s) | Runs com falhas |'
    '|---|---:|---:|---:|---:|---:|---:|---:|'
)

foreach ($r in $resultados) {
    $linhas += "| $($r.No) | $($r.Runs) | $($r.'Mediana (ped/s)') | $($r.'Media (ped/s)') | $($r.'Desvio padrao (ped/s)') | $($r.'Minimo (ped/s)') | $($r.'Maximo (ped/s)') | $($r.'Runs com falhas') |"
}

$linhas | Set-Content -LiteralPath $md -Encoding UTF8

$resultados | Format-Table -AutoSize

Write-Host "`nFicheiros guardados:"
Write-Host $csv
Write-Host $md