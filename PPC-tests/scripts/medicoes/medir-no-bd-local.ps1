param(
    [Parameter(Mandatory = $true)]
    [ValidateSet('node1', 'node2', 'node3')]
    [string]$No,

    [switch]$Teste
)

$ErrorActionPreference = 'Stop'

$pastaTestes = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$scriptK6 = Join-Path $pastaTestes 'availability.js'

$nos = @{
    node1 = 'http://192.168.1.99:8080'
    node2 = 'http://192.168.1.158:8080'
    node3 = 'http://192.168.1.225:8080'
}

$baseUrl = $nos[$No]
$vus = 8

if ($Teste) {
    $warmup = '10s'
    $duracao = '10s'
    $totalRuns = 1
    $tipo = 'teste-curto-bd-local'
} else {
    $warmup = '2m'
    $duracao = '45s'
    $totalRuns = 30
    $tipo = 'bd-local'
}

if (-not (Test-Path -LiteralPath $scriptK6 -PathType Leaf)) {
    throw "Nao encontrei availability.js em $pastaTestes"
}

$data = Get-Date -Format 'yyyyMMdd-HHmmss'
$pasta = Join-Path $pastaTestes "resultados\06-calibracao-nos-fisicos\$tipo-$No-$data"
$pastaNo = Join-Path $pasta $No
New-Item -ItemType Directory -Path $pastaNo -Force | Out-Null

Write-Host "Resultados: $pasta"

function Guardar-Metricas {
    param([string]$Ficheiro)

    Invoke-RestMethod -Uri "$baseUrl/node/metrics" -TimeoutSec 10 |
        ConvertTo-Json -Depth 10 |
        Set-Content -LiteralPath $Ficheiro -Encoding UTF8
}

# Confirma que o nó responde antes de começar.
Invoke-RestMethod -Uri "$baseUrl/node/metrics" -TimeoutSec 10 | Out-Null

Write-Host "Aquecimento de $No durante $warmup..."
k6 run --vus $vus --duration $warmup -e "BASE_URL=$baseUrl" $scriptK6

if ($LASTEXITCODE -ne 0) {
    throw "O aquecimento falhou. Resultados em: $pasta"
}

foreach ($run in 1..$totalRuns) {
    Write-Host "`n$No com BD local - run $run de $totalRuns"

    Guardar-Metricas -Ficheiro (Join-Path $pastaNo "run-$run-before.json")

    $resumo = Join-Path $pastaNo "run-$run-k6.json"
    k6 run --vus $vus --duration $duracao --summary-export $resumo -e "BASE_URL=$baseUrl" $scriptK6
    $codigo = $LASTEXITCODE

    Guardar-Metricas -Ficheiro (Join-Path $pastaNo "run-$run-after.json")

    if ($codigo -ne 0) {
        throw "O k6 falhou na run $run, codigo $codigo. Resultados em: $pasta"
    }
}

Write-Host "`nMedicoes concluidas. Resultados em: $pasta"