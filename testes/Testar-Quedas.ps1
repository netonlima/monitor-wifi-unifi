# Testes automaticos do aviso de quedas repetidas (dados inventados; nao acessa a controladora nem o Google).
# Uso: powershell -ExecutionPolicy Bypass -File .\testes\Testar-Quedas.ps1   (ou -Dir <pasta dos scripts>)
param([string]$Dir = (Split-Path $PSScriptRoot -Parent))
$ErrorActionPreference = 'Stop'
. (Join-Path $Dir 'common.ps1')

$falhas = 0
function Confere([string]$Nome, [bool]$Ok) {
    if ($Ok) { Write-Host "OK    $Nome" } else { Write-Host "FALHA $Nome" -ForegroundColor Red; $script:falhas++ }
}

# Sintaxe dos scripts
foreach ($f in 'common.ps1', 'Checar-Radios5G.ps1', 'Ouvir-ComandosChat.ps1') {
    $err = $null
    $null = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $Dir $f), [ref]$null, [ref]$err)
    Confere "sintaxe $f" ($err.Count -eq 0)
}
$cfgJson = Get-Content (Join-Path $Dir 'config.example.json') -Raw | ConvertFrom-Json
Confere 'config.example tem disconnects' ($cfgJson.detection.disconnects.threshold -eq 20)

function Acoes { $r = Get-DisconnectActions @args; return ,@($r | Where-Object { $_ -is [hashtable] }) }
$now = [datetime]'2026-01-14 10:00'
function Ms([datetime]$t) { ([DateTimeOffset]$t).ToUnixTimeMilliseconds() }
function Ev-Queda([datetime]$t, [string]$ap, [string]$cli, [int]$sig) {
    $j = @{ event = 'CLIENT_DISCONNECTED_WIRELESS'; timestamp = (Ms $t); parameters = @{ DEVICE = @{ name = $ap }; CLIENT = @{ name = $cli; id = 'aa:bb' }; SIGNAL_STRENGTH = @{ name = "$sig" } } } | ConvertTo-Json -Depth 5
    return ($j | ConvertFrom-Json)
}
function Ev-Troca([datetime]$t, [string]$de, [string]$para) {
    $j = @{ event = 'CLIENT_ROAMED'; timestamp = (Ms $t); parameters = @{ DEVICE_FROM = @{ name = $de }; DEVICE_TO = @{ name = $para }; CLIENT = @{ name = 'Celular cc:03' } } } | ConvertTo-Json -Depth 5
    return ($j | ConvertFrom-Json)
}
function Gera([datetime]$fim, [int]$quedas, [int]$trocas = 5) {
    $ev = @()
    for ($i = 0; $i -lt $quedas; $i++) {
        $cli = if ($i % 3 -eq 0) { 'iPhone bb:02' } else { 'iPhone aa:01' }
        $ev += Ev-Queda $fim.AddMinutes(-($i % 55) - 1) 'AP DEPOSITO' $cli (-50 - ($i % 10))
    }
    for ($i = 0; $i -lt $trocas; $i++) { $ev += Ev-Troca $fim.AddMinutes(-$i - 1) 'AP DEPOSITO' 'AP RECEPÇÃO' }
    $ev += Ev-Queda $fim.AddMinutes(-90) 'AP DEPOSITO' 'velho 00:00' -50    # fora da janela
    $ev += Ev-Queda $fim.AddMinutes(-5) 'AP RECEPÇÃO' 'Celular dd:04' -80
    return $ev
}

$cfg = [pscustomobject]@{ excludeAps = @(); detection = [pscustomobject]@{ reminderMinutes = 60; disconnects = [pscustomobject]@{ enabled = $true; mode = 'alert'; threshold = 20; windowMinutes = 60 } } }
$aps = @(
    [pscustomobject]@{ Name = 'AP DEPOSITO'; Mac = 'mac-log' },
    [pscustomobject]@{ Name = 'AP RECEPÇÃO'; Mac = 'mac-exp' }
)

# 1. Contagem
$st = Measure-DisconnectStats (Gera $now 40 7) $now.AddMinutes(-60)
Confere 'conta quedas na janela (ignora a antiga)' ($st['AP DEPOSITO'].Drops -eq 40)
Confere 'conta trocas para outro AP' ($st['AP DEPOSITO'].RoamsOut -eq 7)
Confere 'separa por aparelho' ($st['AP DEPOSITO'].Clients['iPhone aa:01'] -eq 26 -and $st['AP DEPOSITO'].Clients['iPhone bb:02'] -eq 14)
Confere 'outro AP contado a parte' ($st['AP RECEPÇÃO'].Drops -eq 1)
Confere 'sinais guardados' ($st['AP DEPOSITO'].Signals.Count -eq 40)
Confere 'quedas repetidas = 40 - 2 aparelhos' ($st['AP DEPOSITO'].Repeated -eq 38)

# 1b. Almoco: 35 aparelhos caindo uma vez cada nao conta
$almoco = @(); for ($i = 0; $i -lt 35; $i++) { $almoco += Ev-Queda $now.AddMinutes(-$i) 'AP DEPOSITO' ("PC $i") -55 }
$sa = Measure-DisconnectStats $almoco $now.AddMinutes(-60)
Confere 'almoco: 35 quedas, 0 repetidas' ($sa['AP DEPOSITO'].Drops -eq 35 -and $sa['AP DEPOSITO'].Repeated -eq 0)
Confere 'almoco: sem alerta' ((Acoes $cfg @{} $sa $aps $now $true).Count -eq 0)

# 2. Abaixo do limite
$state = @{}
$a = Acoes $cfg $state (Measure-DisconnectStats (Gera $now 20) $now.AddMinutes(-60)) $aps $now $true
Confere 'abaixo do limite: sem aviso' ($a.Count -eq 0)

# 3. Alerta
$a = (Acoes $cfg $state $st $aps $now $true)
Confere 'alerta gerado' ($a.Count -eq 1 -and $a[0].Kind -eq 'disconnects' -and $a[0].Alert)
Confere 'texto do alerta' ($a[0].Text -like '**Alerta - quedas repetidas - AP DEPOSITO**: 40 desconexoes de 2 aparelhos*' -and $a[0].Text -like '*iPhone aa:01 (26x)*' -and $a[0].Text -like '*7 trocas*' -and $a[0].Text -like '*/reiniciar AP DEPOSITO*' -and $a[0].Text -like '*mediano de -5*')
Confere 'evento semanal quedas' ($state['_semana'].events['AP DEPOSITO']['quedas'] -eq 1)
Write-Host "      texto: $($a[0].Text -replace "`n", ' / ')"

# 4. Continua sem repetir antes do lembrete; lembrete depois de 60 min
$t2 = $now.AddMinutes(10)
$a = (Acoes $cfg $state (Measure-DisconnectStats (Gera $t2 45) $t2.AddMinutes(-60)) $aps $t2 $true)
Confere 'sem repeticao antes do lembrete' ($a.Count -eq 0)
Confere 'pico atualizado' ($state['mac-log']['quedas'].peak -eq 43)
$t3 = $now.AddMinutes(60)
$a = (Acoes $cfg $state (Measure-DisconnectStats (Gera $t3 35) $t3.AddMinutes(-60)) $aps $t3 $true)
Confere 'lembrete Continua' ($a.Count -eq 1 -and $a[0].Text -like '**Continua - quedas repetidas*')
Confere 'lembrete nao conta de novo na semana' ($state['_semana'].events['AP DEPOSITO']['quedas'] -eq 1)

# 5. Normaliza depois de 2 checagens abaixo da metade
$t4 = $t3.AddMinutes(5)
$a = (Acoes $cfg $state (Measure-DisconnectStats (Gera $t4 20) $t4.AddMinutes(-60)) $aps $t4 $true)
Confere 'entre metade e limite: segue ativo sem aviso' ($a.Count -eq 0 -and $state['mac-log']['quedas'].active)
$t5 = $t4.AddMinutes(5)
$a = (Acoes $cfg $state (Measure-DisconnectStats (Gera $t5 5) $t5.AddMinutes(-60)) $aps $t5 $true)
Confere '1a checagem baixa: ainda ativo' ($a.Count -eq 0)
$t6 = $t5.AddMinutes(5)
$a = (Acoes $cfg $state (Measure-DisconnectStats (Gera $t6 3) $t6.AddMinutes(-60)) $aps $t6 $true)
Confere 'normalizado' ($a.Count -eq 1 -and $a[0].Text -like '**Quedas normalizadas - AP DEPOSITO**: 3 desconexoes*pico de 43 quedas repetidas.')
Confere 'estado zerado' (-not $state['mac-log']['quedas'].active)

# 6. Fim do expediente encerra sem aviso no Chat
$state = @{}
$null = Get-DisconnectActions $cfg $state $st $aps $now $true
$a = (Acoes $cfg $state $st $aps $now.AddHours(9) $false)
Confere 'fora do expediente: so log' ($a.Count -eq 1 -and $a[0].Kind -eq 'log')
Confere 'fora do expediente: zera' (-not $state['mac-log']['quedas'].active)
$a = (Acoes $cfg $state $st $aps $now.AddHours(10) $false)
Confere 'fora do expediente: nao alerta' ($a.Count -eq 0)

# 7. Registro nao lido ($null): nada muda
$state = @{ 'mac-log' = @{ quedas = @{ active = $true; below = 1; peak = 50; since = $now.ToString('o'); lastAlert = $now.ToString('o') } } }
$a = (Acoes $cfg $state $null $aps $now $true)
Confere 'sem registro: nada' ($a.Count -eq 0 -and $state['mac-log']['quedas'].below -eq 1)

# 8. Desligado e modo log
$cfgOff = [pscustomobject]@{ excludeAps = @(); detection = [pscustomobject]@{ reminderMinutes = 60; disconnects = [pscustomobject]@{ enabled = $false } } }
Confere 'desligado: nada' ((Acoes $cfgOff @{} $st $aps $now $true).Count -eq 0)
$cfgLog = [pscustomobject]@{ excludeAps = @(); detection = [pscustomobject]@{ reminderMinutes = 60; disconnects = [pscustomobject]@{ mode = 'log' } } }
$a = (Acoes $cfgLog @{} $st $aps $now $true)
Confere 'modo log: Alert falso' ($a.Count -eq 1 -and -not $a[0].Alert)
$cfgDef = [pscustomobject]@{ excludeAps = @(); detection = [pscustomobject]@{ reminderMinutes = 60 } }
Confere 'sem bloco no config: padrao 20/alerta' ((Acoes $cfgDef @{} $st $aps $now $true)[0].Alert)

# 9. Resumo semanal
$state = @{}
Add-WeeklyEvent $state 'AP DEPOSITO' 'quedas' $now
Add-WeeklyEvent $state 'AP DEPOSITO' 'quedas' $now
$txt = Format-WeeklySummary $state['_semana'] @() 'Resumo' $now $now
Confere 'resumo semanal mostra quedas' ($txt -like '*Quedas repetidas** (AP derrubando conexoes): AP DEPOSITO 2x*')

# 10. Estado sobrevive a gravar e ler JSON
$state = @{}
$null = Get-DisconnectActions $cfg $state $st $aps $now $true
$env:TMPJ = Join-Path ([IO.Path]::GetTempPath()) ('q' + [guid]::NewGuid().ToString('N') + '.json')
($state | ConvertTo-Json -Depth 10) | Set-Content $env:TMPJ -Encoding UTF8
$back = ConvertTo-HashtableDeep (Get-Content $env:TMPJ -Raw | ConvertFrom-Json)
Remove-Item $env:TMPJ
$t7 = $now.AddMinutes(5)
$a = (Acoes $cfg $back (Measure-DisconnectStats (Gera $t7 40) $t7.AddMinutes(-60)) $aps $t7 $true)
Confere 'estado lido do JSON: sem alerta repetido' ($a.Count -eq 0 -and $back['mac-log']['quedas'].active)

if ($falhas -eq 0) { Write-Host "`nTODOS OS TESTES PASSARAM" -ForegroundColor Green } else { Write-Host "`n$falhas FALHA(S)" -ForegroundColor Red; exit 1 }
