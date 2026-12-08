param(
    [switch]$Teste,
    [switch]$LimparAnterior,
    # Pasta de resultados de uma execucao interrompida (so desta versao do script).
    [string]$Retomar = ''
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$versaoScript = 23

# --- Caminhos e ligacao ---

$pastaTestes = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$scriptK6 = Join-Path $pastaTestes 'carga-mista-90-10.js'

$desktopIp = '192.168.1.87'
$sshUser = 'jperi'
$sshKey = Join-Path $env:USERPROFILE '.ssh\ppc_desktop'

$baseUrl = "http://${desktopIp}:8080"
$urlsNos = @(
    "http://192.168.1.99:8080/node/metrics"
    "http://192.168.1.158:8080/node/metrics"
    "http://192.168.1.225:8080/node/metrics"
)

# Caminhos no DESKTOP.
$jarDesktop = 'C:\Users\jperi\Projects\clinic-scheduler\clinic-distributor\target\clinic-distributor-0.0.1-SNAPSHOT.jar'
$javaDesktop = 'C:\Program Files\Java\jdk-21\bin\java.exe'

# Se o portatil deixar de dar sinal durante este tempo, o desktop termina
# sozinho o distribuidor. Tem de ser maior do que o aquecimento + folga.
$leaseSegundos = 360

$nomeAgente = "ppc-agente-v$versaoScript.ps1"

foreach ($ficheiro in @($scriptK6, (Join-Path $pastaTestes 'horarios-reservas.json'), $sshKey)) {
    if (-not (Test-Path -LiteralPath $ficheiro -PathType Leaf)) {
        throw "Nao encontrei o ficheiro: $ficheiro"
    }
}
foreach ($programa in @('ssh.exe', 'scp.exe', 'k6')) {
    if (-not (Get-Command $programa -ErrorAction SilentlyContinue)) {
        throw "Nao encontrei $programa no PATH."
    }
}

# --- Configuracoes da experiencia ---

$configuracoes = @{
    'RR-1' = @{ Policy = 'round-robin';    Workers = 1; Classe = 'RoundRobinPolicy' }
    'H-1'  = @{ Policy = 'capacity-aware'; Workers = 1; Classe = 'CapacityAwarePolicy' }
    'H-2'  = @{ Policy = 'capacity-aware'; Workers = 2; Classe = 'CapacityAwarePolicy' }
    'H-4'  = @{ Policy = 'capacity-aware'; Workers = 4; Classe = 'CapacityAwarePolicy' }
    'H-8'  = @{ Policy = 'capacity-aware'; Workers = 8; Classe = 'CapacityAwarePolicy' }
}

# Uma ordem diferente por ronda.
$ordens = @(
    'RR-1,H-2,H-8,H-1,H-4'
    'H-4,H-1,RR-1,H-8,H-2'
    'H-2,RR-1,H-4,H-8,H-1'
)

$vus = 24

if ($Teste) {
    $ordens = @('RR-1,H-1')
    $runsPorBloco = 1
    $warmup = '10s'
    $duracao = '10s'
    $tipo = 'teste-curto-mista-90-10'
} else {
    $runsPorBloco = 10
    $warmup = '2m'
    $duracao = '45s'
    $tipo = 'experiencia-mista-90-10'
}

# ---------------------------------------------------------------------------
# Agente que corre no DESKTOP. E copiado por scp no inicio de cada execucao.
# Cada pedido e uma chamada SSH curta. Quem mantem o Java vivo e um processo
# supervisor local ao desktop, que nao depende de nenhuma sessao SSH.
# ---------------------------------------------------------------------------

$agente = @'
param(
    [Parameter(Mandatory = $true)]
    [ValidateSet('iniciar', 'supervisor', 'estado', 'parar', 'recuperar', 'limparbd')]
    [string]$Modo,
    [string]$Token = '',
    [string]$Politica = '',
    [int]$Workers = 0,
    [int]$LeaseSegundos = 360
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$java = '__JAVA__'
$jar = '__JAR__'
$raiz = Join-Path $env:USERPROFILE 'ppc-experiment'

$jarPattern = '(?:^|\s)-jar\s+"?' + [regex]::Escape($jar) + '"?(?:\s|$)'
$tokenPattern = '-Dppc\.experiment\.token=([0-9a-f]{32})'

function Get-Pasta([string]$t) {
    if ($t -notmatch '^[0-9a-f]{32}$') { throw "Token invalido: '$t'" }
    Join-Path $raiz $t
}

function Get-Donos8080 {
    @(Get-NetTCPConnection -State Listen |
        Where-Object { $_.LocalPort -eq 8080 } |
        Select-Object -ExpandProperty OwningProcess -Unique)
}

# Apenas java.exe com o JAR indicado E o token indicado.
function Get-JavaDoToken([string]$t) {
    @(Get-CimInstance Win32_Process -Filter "Name = 'java.exe'" |
        Where-Object {
            $_.CommandLine -match $jarPattern -and
            $_.CommandLine -match ('-Dppc\.experiment\.token=' + $t)
        })
}

function Read-Estado([string]$pasta) {
    $f = Join-Path $pasta 'estado.json'
    if (-not (Test-Path -LiteralPath $f)) { return $null }
    Get-Content -LiteralPath $f -Raw | ConvertFrom-Json
}

function Write-Estado([string]$pasta, $dados) {
    $tmp = Join-Path $pasta 'estado.tmp'
    $dados | ConvertTo-Json -Compress | Set-Content -LiteralPath $tmp -Encoding UTF8
    Move-Item -LiteralPath $tmp -Destination (Join-Path $pasta 'estado.json') -Force
}

# Confirma que o PID ainda e o mesmo processo (os PIDs sao reutilizados).
function Get-ProcessoVerificado($idProc, $ticks) {
    if (-not $idProc) { return $null }
    $p = Get-Process -Id $idProc -ErrorAction SilentlyContinue
    # Tolerancia de 1 s (10 000 000 ticks) na hora de arranque.
    if ($p -and [math]::Abs($p.StartTime.ToUniversalTime().Ticks - [long]$ticks) -lt 10000000) { return $p }
    return $null
}

function Get-Cauda([string]$pasta) {
    $linhas = @()
    foreach ($nome in @('supervisor-erro.log', 'java-err.log', 'java-out.log')) {
        $f = Join-Path $pasta $nome
        if (Test-Path -LiteralPath $f) {
            $linhas += "--- $nome ---"
            $linhas += @(Get-Content -LiteralPath $f -Tail 15 | ForEach-Object { "$_" })
        }
    }
    $linhas -join "`n"
}

function Stop-Bloco([string]$t) {
    $pasta = Get-Pasta $t
    $parados = @()
    $temPasta = Test-Path -LiteralPath $pasta
    # Sem pasta e sem Java com este token, o bloco nunca arrancou: nada a parar.
    if (-not $temPasta -and @(Get-JavaDoToken $t).Count -eq 0) { return $parados }
    # Sem pasta mas com Java: orfao da versao anterior do script.
    if ($temPasta) {
        Set-Content -LiteralPath (Join-Path $pasta 'stop') -Value 'stop'
        $estado = Read-Estado $pasta
        $limite = (Get-Date).AddSeconds(20)
        while ((Get-Date) -lt $limite) {
            $estado = Read-Estado $pasta
            if ($estado -and $estado.fase -eq 'terminado') { break }
            if ($estado -and -not (Get-ProcessoVerificado $estado.supervisorPid $estado.supervisorTicks)) { break }
            Start-Sleep -Milliseconds 500
        }
        # Rede de seguranca: supervisor morto deixa o Java orfao.
        if ($estado -and $estado.fase -ne 'terminado') {
            $p = Get-ProcessoVerificado $estado.javaPid $estado.javaTicks
            if ($p) { Stop-Process -Id $p.Id -Force; $parados += $p.Id }
        }
    }
    foreach ($proc in (Get-JavaDoToken $t)) {
        try {
            Stop-Process -Id $proc.ProcessId -Force
            $parados += $proc.ProcessId
        } catch {
            if (Get-Process -Id $proc.ProcessId -ErrorAction SilentlyContinue) { throw }
        }
    }
    $limite = (Get-Date).AddSeconds(15)
    do {
        $restantes = @(Get-JavaDoToken $t)
        $donos = @(Get-Donos8080)
        if ($restantes.Count -eq 0 -and $donos.Count -eq 0) { return $parados }
        Start-Sleep -Milliseconds 500
    } while ((Get-Date) -lt $limite)
    throw "Depois de parar o bloco: java do bloco=$($restantes.ProcessId -join ','); donos da porta 8080=$($donos -join ',')."
}

function Invoke-Supervisor {
    $pasta = Get-Pasta $Token
    $p = $null
    $motivo = 'erro-no-supervisor'
    $codigo = $null
    $estado = $null
    try {
        $eu = Get-Process -Id $PID
        $argumentos = "-Dppc.experiment.token=$Token -jar `"$jar`" " +
            "--distributor.policy=$Politica --distributor.workers=$Workers --spring.config.additional-location=file:C:/Users/jperi/Projects/clinic-scheduler/clinic-distributor/config/fisico.properties"
        $p = Start-Process -FilePath $java -ArgumentList $argumentos `
            -WorkingDirectory $env:USERPROFILE -NoNewWindow -PassThru `
            -RedirectStandardOutput (Join-Path $pasta 'java-out.log') `
            -RedirectStandardError (Join-Path $pasta 'java-err.log')
        $null = $p.Handle   # necessario para ler ExitCode no PowerShell 5.1
        $estado = [ordered]@{
            fase = 'a-correr'
            supervisorPid = $PID
            supervisorTicks = $eu.StartTime.ToUniversalTime().Ticks
            javaPid = $p.Id
            javaTicks = $p.StartTime.ToUniversalTime().Ticks
            motivo = ''
            codigoSaida = $null
        }
        Write-Estado $pasta $estado

        $lease = Join-Path $pasta 'lease'
        while ($true) {
            if ($p.HasExited) { $motivo = 'java-terminou'; break }
            if (Test-Path -LiteralPath (Join-Path $pasta 'stop')) { $motivo = 'pedido-de-paragem'; break }
            $idade = ((Get-Date).ToUniversalTime() - (Get-Item -LiteralPath $lease).LastWriteTimeUtc).TotalSeconds
            if ($idade -gt $LeaseSegundos) { $motivo = 'lease-expirada'; break }
            Start-Sleep -Seconds 1
        }
    } catch {
        Set-Content -LiteralPath (Join-Path $pasta 'supervisor-erro.log') -Value ($_ | Out-String)
    } finally {
        if ($p) {
            if (-not $p.HasExited) {
                # Termina o filho deste supervisor e eventuais processos criados por ele.
                foreach ($proc in (Get-JavaDoToken $Token)) {
                    Stop-Process -Id $proc.ProcessId -Force -ErrorAction SilentlyContinue
                }
                if (-not $p.HasExited) { $p.Kill() }
                $null = $p.WaitForExit(10000)
            }
            if ($p.HasExited) { $codigo = $p.ExitCode }
        }
        if (-not $estado) { $estado = [ordered]@{ fase = ''; supervisorPid = $PID; supervisorTicks = 0; javaPid = 0; javaTicks = 0; motivo = ''; codigoSaida = $null } }
        $estado.fase = 'terminado'
        $estado.motivo = $motivo
        $estado.codigoSaida = $codigo
        Write-Estado $pasta $estado
    }
}

if ($Modo -eq 'supervisor') {
    Invoke-Supervisor
    exit 0
}

try {
    $r = [ordered]@{ ok = $true }

    if ($Modo -eq 'iniciar') {
        foreach ($f in @($java, $jar)) {
            if (-not (Test-Path -LiteralPath $f -PathType Leaf)) { throw "Nao encontrei no desktop: $f" }
        }
        if ($Politica -notmatch '^[a-z-]+$' -or $Workers -lt 1) { throw 'Politica ou workers invalidos.' }
        $donos = @(Get-Donos8080)
        if ($donos.Count -ne 0) { throw "Porta 8080 ocupada no desktop (PID: $($donos -join ', ')). Se for de um teste anterior, usa -LimparAnterior." }

        $pasta = Get-Pasta $Token
        New-Item -ItemType Directory -Path $pasta -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $pasta 'lease') -Value 'lease'

        # Criado pelo WMI: fica fora da sessao SSH e sobrevive ao fecho dela.
        $linha = "powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass " +
            "-File `"$PSCommandPath`" -Modo supervisor -Token $Token " +
            "-Politica $Politica -Workers $Workers -LeaseSegundos $LeaseSegundos"
        $criado = Invoke-CimMethod -ClassName Win32_Process -MethodName Create `
            -Arguments @{ CommandLine = $linha; CurrentDirectory = $env:USERPROFILE }
        if ($criado.ReturnValue -ne 0) { throw "Nao foi possivel criar o supervisor (WMI: $($criado.ReturnValue))." }

        $r.supervisorPid = $criado.ProcessId
        $r.jarSha256 = (Get-FileHash -LiteralPath $jar -Algorithm SHA256).Hash
        $r.java = (Get-Item -LiteralPath $java).VersionInfo.ProductVersion
    }
    elseif ($Modo -eq 'estado') {
        $pasta = Get-Pasta $Token
        if (-not (Test-Path -LiteralPath $pasta)) { throw 'O bloco nao existe no desktop.' }
        (Get-Item -LiteralPath (Join-Path $pasta 'lease')).LastWriteTimeUtc = (Get-Date).ToUniversalTime()

        $estado = Read-Estado $pasta
        $donos = @(Get-Donos8080)
        $r.fase = 'a-arrancar'
        $r.javaPid = 0
        $r.javaVivo = $false
        $r.portaDoBloco = $false
        $r.donosPorta = $donos -join ','
        $r.motivo = ''
        $r.codigoSaida = $null
        if ($estado) {
            $r.fase = $estado.fase
            $r.javaPid = $estado.javaPid
            $r.motivo = $estado.motivo
            $r.codigoSaida = $estado.codigoSaida
            $r.javaVivo = [bool](Get-ProcessoVerificado $estado.javaPid $estado.javaTicks)
            $meus = @($estado.javaPid) + @(Get-JavaDoToken $Token | ForEach-Object { $_.ProcessId })
            $r.portaDoBloco = ($donos.Count -eq 1 -and $r.javaVivo -and ($meus -contains $donos[0]))
        }
        $r.logs = Get-Cauda $pasta
    }
    elseif ($Modo -eq 'parar') {
        $r.parados = @(Stop-Bloco $Token) -join ','
    }
    elseif ($Modo -eq 'limparbd') {
        $sql = "DELETE FROM bookings WHERE client_email ~ '^ppc-[0-9a-f]{32}@ppc-teste[.]invalid$';"
        $saida = & docker exec clinic-postgres psql -X -v ON_ERROR_STOP=1 -U clinic -d clinic_scheduler -c $sql 2>&1
        if ($LASTEXITCODE -ne 0) { throw "Falha na limpeza da BD: $($saida -join ' ')" }
        $r.resultado = $saida -join ' '
    }
    elseif ($Modo -eq 'recuperar') {
        $tokens = @(Get-CimInstance Win32_Process -Filter "Name = 'java.exe'" |
            Where-Object { $_.CommandLine -match $jarPattern -and $_.CommandLine -match $tokenPattern } |
            ForEach-Object { [regex]::Match($_.CommandLine, $tokenPattern).Groups[1].Value } |
            Select-Object -Unique)
        foreach ($t in $tokens) { $null = Stop-Bloco $t }
        $donos = @(Get-Donos8080)
        if ($donos.Count -ne 0) { throw "A porta 8080 e usada por um processo que nao e desta experiencia (PID: $($donos -join ', ')). Nao o terminei." }
        $r.blocosParados = $tokens.Count
    }

    Write-Output ('PPC-JSON:' + ($r | ConvertTo-Json -Compress))
    exit 0
} catch {
    $falha = [ordered]@{ ok = $false; erro = "$($_.Exception.Message)" }
    Write-Output ('PPC-JSON:' + ($falha | ConvertTo-Json -Compress))
    exit 1
}
'@

# --- Comunicacao com o desktop ---

$opcoesSsh = @(
    '-i', $sshKey
    '-o', 'BatchMode=yes'
    '-o', 'ConnectTimeout=15'
    '-o', 'ServerAliveInterval=5'
    '-o', 'ServerAliveCountMax=3'
)

function Instalar-Agente {
    $texto = $agente.Replace('__JAVA__', $javaDesktop.Replace("'", "''")).Replace('__JAR__', $jarDesktop.Replace("'", "''"))
    $local = Join-Path ([System.IO.Path]::GetTempPath()) $nomeAgente
    Set-Content -LiteralPath $local -Value $texto -Encoding ASCII
    & scp.exe @opcoesSsh $local "${sshUser}@${desktopIp}:$nomeAgente"
    if ($LASTEXITCODE -ne 0) { throw "Nao consegui copiar o agente para o desktop (scp: $LASTEXITCODE)." }
}

function Invoke-Agente {
    param(
        [string]$Modo,
        [string]$Argumentos = '',
        [int]$Tentativas = 1
    )

    $remoto = "powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $nomeAgente -Modo $Modo $Argumentos"

    for ($t = 1; $t -le $Tentativas; $t++) {
        $linhas = @(& ssh.exe -n @opcoesSsh "${sshUser}@${desktopIp}" $remoto)
        $codigo = $LASTEXITCODE
        $resposta = @($linhas | Where-Object { "$_".StartsWith('PPC-JSON:') }) | Select-Object -Last 1

        if ($resposta) {
            $obj = "$resposta".Substring(9) | ConvertFrom-Json
            if (-not $obj.ok) { throw "Desktop ($Modo): $($obj.erro)" }
            return $obj
        }
        if ($t -lt $Tentativas) { Start-Sleep -Seconds 5 }
    }
    throw "Desktop ($Modo): sem resposta valida (codigo SSH $codigo). Saida: $($linhas -join ' | ')"
}

function Get-EstadoBloco {
    Invoke-Agente -Modo estado -Argumentos "-Token $script:token" -Tentativas 3
}

# Cada falha diz exatamente qual foi a condicao.
function Confirmar-Distribuidor {
    $e = Get-EstadoBloco
    $problema = $null
    if ($e.fase -ne 'a-correr') {
        $problema = "o supervisor esta na fase '$($e.fase)' (motivo: $($e.motivo); codigo do Java: $($e.codigoSaida))"
    } elseif (-not $e.javaVivo) {
        $problema = "o processo Java $($e.javaPid) ja nao existe"
    } elseif (-not $e.portaDoBloco) {
        $problema = "a porta 8080 nao pertence a este bloco (Java: $($e.javaPid); donos: $($e.donosPorta))"
    }
    if ($problema) { throw "Distribuidor invalido: $problema.`n$($e.logs)" }
    return $e
}

function Esperar-Distribuidor {
    param([string]$ClasseEsperada, [int]$WorkersEsperados)

    $limite = (Get-Date).AddMinutes(2)
    $ultimoErro = 'Sem resposta.'
    while ((Get-Date) -lt $limite) {
        $e = Get-EstadoBloco
        if ($e.fase -eq 'terminado') {
            throw "O distribuidor terminou no arranque (motivo: $($e.motivo); codigo: $($e.codigoSaida)).`n$($e.logs)"
        }
        if ($e.portaDoBloco) {
            try {
                $cfg = Invoke-RestMethod -Uri "$baseUrl/distributor/configuration" -TimeoutSec 5
                if ($cfg.policy -ne $ClasseEsperada -or [int]$cfg.workers -ne $WorkersEsperados) {
                    throw "CONFIG: inesperada: $($cfg.policy), $($cfg.workers) workers."
                }
                $e = Confirmar-Distribuidor
                Write-Host "Distribuidor pronto: PID remoto $($e.javaPid), $ClasseEsperada, $WorkersEsperados worker(s)"
                return $cfg
            } catch {
                if ($_.Exception.Message -like 'CONFIG:*') { throw }
                $ultimoErro = $_.Exception.Message
            }
        }
        else {
            $ultimoErro = "A porta 8080 ainda nao pertence ao bloco (Java vivo: $($e.javaVivo))."
        }
        Start-Sleep -Seconds 2
    }
    $e = Get-EstadoBloco
    throw "Distribuidor nao ficou pronto em 2 min. Fase: $($e.fase); donos 8080: $($e.donosPorta); ultimo erro HTTP: $ultimoErro`n$($e.logs)"
}

function Parar-Distribuidor {
    param([string]$PastaBloco)

    # Sem escrever no pipeline: isto tambem corre no finally depois de Ctrl+C.
    $r = Invoke-Agente -Modo parar -Argumentos "-Token $script:token" -Tentativas 3
    Write-Host "Distribuidor parado. PIDs terminados diretamente: '$($r.parados)' (vazio = parado pelo supervisor)"

    foreach ($nome in @('java-out.log', 'java-err.log', 'estado.json')) {
        $null = & scp.exe @opcoesSsh "${sshUser}@${desktopIp}:ppc-experiment/$script:token/$nome" (Join-Path $PastaBloco $nome)
        if ($LASTEXITCODE -ne 0) { Write-Warning "Nao consegui copiar $nome do desktop." }
    }
}

function Guardar-Metricas {
    param([string]$Ficheiro)

    $distribuidor = Invoke-RestMethod -Uri "$baseUrl/distributor/metrics" -TimeoutSec 10
    $nosDistribuidor = Invoke-RestMethod -Uri "$baseUrl/distributor/nodes" -TimeoutSec 10
    $node1 = Invoke-RestMethod -Uri $urlsNos[0] -TimeoutSec 10
    $node2 = Invoke-RestMethod -Uri $urlsNos[1] -TimeoutSec 10
    $node3 = Invoke-RestMethod -Uri $urlsNos[2] -TimeoutSec 10

    [ordered]@{
        instante = (Get-Date).ToString('o')
        distribuidor = $distribuidor
        nosDistribuidor = $nosDistribuidor
        node1 = $node1
        node2 = $node2
        node3 = $node3
    } | ConvertTo-Json -Depth 10 |
        Set-Content -LiteralPath $Ficheiro -Encoding UTF8
}

# Codigo 99 = thresholds do k6 nao cumpridos. E um resultado, nao uma avaria.
function Invoke-K6 {
    param([string]$Duracao, [string]$Resumo = '')

    $runId = 'ppc-' + [guid]::NewGuid().ToString('N')
    Write-Host "RUN_ID: $runId"
    if ($Resumo) { Set-Content -LiteralPath ($Resumo + '.run-id.txt') -Value $runId -Encoding ASCII }
    $argsK6 = @('run', '--vus', $vus, '--duration', $Duracao, '-e', "BASE_URL=$baseUrl", '-e', "RUN_ID=$runId")
    if ($Resumo) { $argsK6 += @('--summary-export', $Resumo) }
    $argsK6 += $scriptK6

    & k6 @argsK6 | Out-Host
    $codigo = $LASTEXITCODE

    if ($codigo -eq 99) {
        Write-Warning 'k6: thresholds nao cumpridos (codigo 99). A continuar.'
    } elseif ($codigo -ne 0) {
        throw "O k6 falhou (codigo $codigo)."
    }
    if ($Resumo -and -not (Test-Path -LiteralPath $Resumo)) {
        throw "O k6 nao criou o resumo: $Resumo"
    }
    return $codigo
}

function Esperar-SistemaVazio {
    $limite = (Get-Date).AddSeconds(180)
    $estaveis = 0
    while ((Get-Date) -lt $limite) {
        $d = Invoke-RestMethod -Uri "$baseUrl/distributor/metrics" -TimeoutSec 10
        $respostaNos = Invoke-RestMethod -Uri "$baseUrl/distributor/nodes" -TimeoutSec 10
        $dn = @($respostaNos | ForEach-Object {
            if ($null -ne $_.value) { $_.value } else { $_ }
        })
        $vazio = ($null -ne $d.queuedRequests -and [long]$d.queuedRequests -eq 0 -and $dn.Count -eq 3)
        foreach ($n in $dn) { if ($null -eq $n.pendingRequests -or [long]$n.pendingRequests -ne 0) { $vazio = $false } }
        foreach ($url in $urlsNos) {
            $m = Invoke-RestMethod -Uri $url -TimeoutSec 10
            if ($null -eq $m.queuedRequests -or $null -eq $m.booking.started -or $null -eq $m.booking.completed -or $null -eq $m.availability.started -or $null -eq $m.availability.completed) { throw 'Metricas incompletas: impossivel confirmar que os nos terminaram.' }
            if ([long]$m.queuedRequests -ne 0 -or [long]$m.booking.started -ne [long]$m.booking.completed -or [long]$m.availability.started -ne [long]$m.availability.completed) { $vazio = $false }
        }
        if ($vazio) { $estaveis++ } else { $estaveis = 0 }
        if ($estaveis -ge 3) { return }
        Start-Sleep -Seconds 2
    }
    throw 'Sistema nao ficou sem pedidos em 180 segundos; limpeza nao efetuada.'
}

function Limpar-ReservasTeste {
    Esperar-SistemaVazio
    $resultado = Invoke-Agente -Modo limparbd
    Write-Host "Limpeza das reservas de teste: $($resultado.resultado)"
}

# --- Execucao ---

if ($Retomar) {
    $pastaResultados = (Resolve-Path -LiteralPath $Retomar).Path
    $anterior = Get-Content -LiteralPath (Join-Path $pastaResultados 'experiencia.json') -Raw | ConvertFrom-Json
    if ($anterior.versaoScript -ne $versaoScript -or $anterior.tipo -ne $tipo -or
        [int]$anterior.vus -ne $vus -or $anterior.duracao -ne $duracao -or
        $anterior.warmup -ne $warmup -or [int]$anterior.runsPorBloco -ne $runsPorBloco -or
        ($anterior.ordens -join ';') -ne ($ordens -join ';')) {
        throw 'A pasta a retomar foi criada com outra versao ou outros parametros (usaste -Teste so numa das vezes?).'
    }
} else {
    $data = Get-Date -Format 'yyyyMMdd-HHmmss'
    $pastaResultados = Join-Path $pastaTestes "resultados\08-carga-mista-90-10-fisicos\$tipo-$data"
    New-Item -ItemType Directory -Path $pastaResultados -Force | Out-Null

    [ordered]@{
        versaoScript = $versaoScript
        tipo = $tipo
        inicio = (Get-Date).ToString('o')
        vus = $vus
        warmup = $warmup
        duracao = $duracao
        runsPorBloco = $runsPorBloco
        ordens = $ordens
        desktopIp = $desktopIp
        jarDesktop = $jarDesktop
        javaDesktop = $javaDesktop
    } | ConvertTo-Json -Depth 5 |
        Set-Content -LiteralPath (Join-Path $pastaResultados 'experiencia.json') -Encoding UTF8
}

Write-Host "Resultados: $pastaResultados"

# Verificacoes antes de arrancar seja o que for.
foreach ($url in $urlsNos) {
    try { $null = Invoke-RestMethod -Uri $url -TimeoutSec 10 }
    catch { throw "No indisponivel antes de comecar: $url ($($_.Exception.Message))" }
}

Instalar-Agente

if ($LimparAnterior) {
    $r = Invoke-Agente -Modo recuperar
    Write-Host "Limpeza: $($r.blocosParados) bloco(s) anterior(es) terminado(s)."
}

$ronda = 0

foreach ($ordem in $ordens) {
    $ronda++
    $posicao = 0

    foreach ($nome in ($ordem -split ',')) {
        $posicao++
        $config = $configuracoes[$nome]
        $pastaBloco = Join-Path $pastaResultados ("ronda-{0}\{1}" -f $ronda, $nome)

        if (Test-Path -LiteralPath (Join-Path $pastaBloco 'concluido.json')) {
            Write-Host "Ronda $ronda - $nome ja concluido. A saltar."
            continue
        }
        if (Test-Path -LiteralPath $pastaBloco) {
            # Bloco incompleto: guarda-se com outro nome e repete-se por inteiro.
            $novoNome = "$nome.incompleto-" + (Get-Date -Format 'yyyyMMdd-HHmmss')
            Rename-Item -LiteralPath $pastaBloco -NewName $novoNome
        }
        New-Item -ItemType Directory -Path $pastaBloco -Force | Out-Null

        Write-Host "`nRonda $ronda - posicao $posicao - $nome"

        # O token existe antes do arranque, para o finally poder limpar sempre.
        $script:token = [guid]::NewGuid().ToString('N')
        $blocoOk = $false

        try {
            $inicio = Invoke-Agente -Modo iniciar -Argumentos (
                "-Token $script:token -Politica $($config.Policy) " +
                "-Workers $($config.Workers) -LeaseSegundos $leaseSegundos")

            $ativa = Esperar-Distribuidor -ClasseEsperada $config.Classe -WorkersEsperados $config.Workers

            [ordered]@{
                ronda = $ronda
                posicao = $posicao
                nome = $nome
                token = $script:token
                configuracaoAtiva = $ativa
                jarSha256 = $inicio.jarSha256
                javaVersao = $inicio.java
                inicioBloco = (Get-Date).ToString('o')
            } | ConvertTo-Json -Depth 5 |
                Set-Content -LiteralPath (Join-Path $pastaBloco 'bloco.json') -Encoding UTF8

            Limpar-ReservasTeste
            Write-Host "Aquecimento: $warmup"
            $null = Invoke-K6 -Duracao $warmup
            $null = Confirmar-Distribuidor
            Limpar-ReservasTeste

            $codigos = @()
            foreach ($run in 1..$runsPorBloco) {
                Write-Host "$nome - ronda $ronda - run $run de $runsPorBloco"
                $prefixo = "run-$run"

                Guardar-Metricas -Ficheiro (Join-Path $pastaBloco "$prefixo-before.json")

                $erroK6 = $null
                try {
                    $codigos += Invoke-K6 -Duracao $duracao -Resumo (Join-Path $pastaBloco "$prefixo-k6.json")
                } catch {
                    $erroK6 = $_
                }

                # Tenta guardar o estado final mesmo se o k6 falhou, sem esconder esse erro.
                try {
                    Guardar-Metricas -Ficheiro (Join-Path $pastaBloco "$prefixo-after.json")
                } catch {
                    if (-not $erroK6) { throw }
                    Write-Warning "Tambem falharam as metricas finais: $($_.Exception.Message)"
                }
                if ($erroK6) { throw $erroK6 }

                # Confirma que o mesmo Java continua a servir e renova a lease.
                $null = Confirmar-Distribuidor
                Limpar-ReservasTeste
            }
            $blocoOk = $true
        } finally {
            try { Limpar-ReservasTeste } catch { Write-Warning "Limpeza final falhou: $($_.Exception.Message)"; $blocoOk = $false }
            try {
                Parar-Distribuidor -PastaBloco $pastaBloco
            } catch {
                Write-Warning "Falhou o encerramento: $($_.Exception.Message)"
                Write-Warning "O desktop termina o distribuidor sozinho ao fim de $leaseSegundos s sem sinal."
                if ($blocoOk) { throw }
            }
        }

        if (-not $blocoOk) { throw "Bloco incompleto ou limpeza final falhou; verifica a BD antes de retomar." }
        # So se marca como concluido depois de medir E de parar com sucesso.
        [ordered]@{ fim = (Get-Date).ToString('o'); codigosK6 = $codigos } |
            ConvertTo-Json |
            Set-Content -LiteralPath (Join-Path $pastaBloco 'concluido.json') -Encoding UTF8
    }
}

Write-Host "`nMedicoes concluidas. Resultados em: $pastaResultados"
