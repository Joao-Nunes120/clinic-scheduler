param(
    [switch]$Teste
)

$ErrorActionPreference = 'Stop'

# O script está em PPC-tests\scripts\medicoes.
$pastaTestes = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$scriptK6 = Join-Path $pastaTestes 'availability.js'

$vus = 8

if ($Teste) {
    $warmup = '10s'
    $duracao = '5m'
    $totalRuns = 1
    $tipo = 'teste-curto'
} else {
    $warmup = '2m'
    $duracao = '45s'
    $totalRuns = 30
    $tipo = 'serie'
}

$nos = @(
    @{ Nome = 'node1'; Url = 'http://192.168.1.99:8080' }
    @{ Nome = 'node2'; Url = 'http://192.168.1.158:8080' }
    @{ Nome = 'node3'; Url = 'http://192.168.1.225:8080' }
)

if (-not (Test-Path -LiteralPath $scriptK6 -PathType Leaf)) {
    throw "Nao encontrei availability.js em $pastaTestes"
}

$data = Get-Date -Format 'yyyyMMdd-HHmmss'
$pasta = Join-Path $pastaTestes "resultados\06-calibracao-nos-fisicos\$tipo-$data"
New-Item -ItemType Directory -Path $pasta -Force | Out-Null

Write-Host "Resultados: $pasta"

function Esperar-No {
    param([string]$BaseUrl)

    $limite = (Get-Date).AddMinutes(3)

    do {
        try {
            Invoke-RestMethod -Uri "$BaseUrl/node/metrics" -TimeoutSec 5 | Out-Null
            return
        } catch {
            Start-Sleep -Seconds 2
        }
    } while ((Get-Date) -lt $limite)

    throw "O no em $BaseUrl nao ficou pronto dentro de 3 minutos."
}

function Guardar-Metricas {
    param(
        [string]$BaseUrl,
        [string]$Ficheiro
    )

    Invoke-RestMethod -Uri "$BaseUrl/node/metrics" -TimeoutSec 10 |
        ConvertTo-Json -Depth 10 |
        Set-Content -LiteralPath $Ficheiro -Encoding UTF8
}

foreach ($no in $nos) {
    $nome = $no.Nome
    $baseUrl = $no.Url
    $pastaNo = Join-Path $pasta $nome

    New-Item -ItemType Directory -Path $pastaNo -Force | Out-Null

    Write-Host "`nA verificar $nome em $baseUrl..."
    Esperar-No -BaseUrl $baseUrl

    Write-Host "Aquecimento de $nome durante $warmup..."
    k6 run --vus $vus --duration $warmup -e "BASE_URL=$baseUrl" $scriptK6

    if ($LASTEXITCODE -ne 0) {
        throw "O aquecimento de $nome falhou. Resultados em: $pasta"
    }

    foreach ($run in 1..$totalRuns) {
        Write-Host "`n$nome - run $run de $totalRuns"

        $antes = Join-Path $pastaNo "run-$run-before.json"
        $resumo = Join-Path $pastaNo "run-$run-k6.json"
        $depois = Join-Path $pastaNo "run-$run-after.json"

        Guardar-Metricas -BaseUrl $baseUrl -Ficheiro $antes

        k6 run --vus $vus --duration $duracao --summary-export $resumo -e "BASE_URL=$baseUrl" $scriptK6
        $codigo = $LASTEXITCODE

        Guardar-Metricas -BaseUrl $baseUrl -Ficheiro $depois

        if ($codigo -ne 0) {
            throw "O k6 falhou em $nome, run $run, codigo $codigo. Resultados em: $pasta"
        }
    }
}

Write-Host "`nMedicoes concluidas. Resultados em: $pasta"