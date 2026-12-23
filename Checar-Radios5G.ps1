<#
.SYNOPSIS
    Checa se algum AP esta com o radio de 5 GHz travado e avisa no Google Chat.
.DESCRIPTION
    Suspeita de travamento: o AP tem 0 clientes em 5 GHz e pelo menos N clientes em 2,4 GHz
    com sinal forte que costumam usar 5 GHz (o monitor aprende quais aparelhos ja foram vistos
    em 5 GHz). O alerta so e enviado depois de X checagens seguidas com o mesmo resultado, e por
    padrao essa regra so vale no expediente (a noite o 5 GHz fica vazio porque os notebooks
    desligam).
    Segunda regra (radio mudo): o 5 GHz com 0% de transmissao e recepcao proprias em
    checagens seguidas. Funciona com o AP vazio, porque um radio funcionando sempre transmite
    os anuncios da rede. Com detection.silentRadio.mode = "log", so registra no log
    (periodo de observacao); com "alert", tambem avisa no Chat.
    Tambem avisa quando um AP reiniciou (pelo Chat, pela controladora ou por falta de energia)
    e quando um AP derruba conexoes demais (quedas repetidas, lidas do registro da controladora).
    A tarefa dispara a cada 5 minutos: no expediente checa sempre; fora dele (noite, fim de
    semana, feriado) checa uma vez a cada offHoursIntervalMinutes.
.PARAMETER Teste
    Ignora o horario e envia ao Chat um resumo da situacao atual de todos os APs.
#>
param([switch]$Teste)

. "$PSScriptRoot\common.ps1"
$cfg = Get-AppConfig

$stateFile = 'estado-checagem.json'
$state = Read-JsonState $stateFile
$now = Get-Date

if (-not $Teste -and -not (Test-ShouldRunNow $cfg $state $now)) { exit 0 }

$dropWindow = if ($cfg.detection.disconnects -and $null -ne $cfg.detection.disconnects.windowMinutes) { [int]$cfg.detection.disconnects.windowMinutes } else { 60 }
$clientEvents = $null
try {
    Connect-Unifi $cfg
    try {
        $data = Get-UnifiData
        # Registro de quedas e trocas de AP (para o aviso de quedas repetidas). Uma falha aqui
        # nao impede as outras regras.
        if (-not ($cfg.detection.disconnects -and $cfg.detection.disconnects.enabled -eq $false)) {
            try { $clientEvents = Get-UnifiClientEvents $now.AddMinutes(-$dropWindow) $now }
            catch { Write-AppLog 'checagem' "Aviso: nao foi possivel ler o registro de quedas: $($_.Exception.Message)" }
        }
    } finally { Disconnect-Unifi }
} catch {
    Write-AppLog 'checagem' "ERRO ao ler a controladora: $($_.Exception.Message)"
    throw
}

$memDays = if ($null -ne $cfg.detection.dualBandMemoryDays) { [int]$cfg.detection.dualBandMemoryDays } else { 30 }
$dualBand = Update-DualBandMemory $state $data.Clients $now $memDays
$aps = @(Measure-ApSnapshot $cfg $data.Devices $data.Clients $dualBand)

# Metricas de cada AP, para conferir as regras depois. Formato:
# nome=clientes5/clientes24(fortes que usam 5 GHz) cu tx rx pk (5 GHz) g(uso 2,4 GHz) up(minutos ligado)
# q = quedas/quedas repetidas do AP na janela do aviso de quedas repetidas (vazio se nao leu o registro).
$dropStats = if ($null -ne $clientEvents) { Measure-DisconnectStats $clientEvents $now.AddMinutes(-$dropWindow) } else { $null }
$metrics = ($aps | Sort-Object Name | ForEach-Object {
    $q = if ($null -eq $dropStats) { '' } elseif ($dropStats[$_.Name]) { "$($dropStats[$_.Name].Drops)/$($dropStats[$_.Name].Repeated)" } else { '0/0' }
    '{0}={1}/{2}({3}) cu{4} tx{5} rx{6} pk{7} g{8} up{9} q{10}' -f $_.Name, $_.Clients5, $_.Clients24, $_.Strong24Dual, $_.CuTotal5, $_.CuSelfTx5, $_.CuSelfRx5, $_.TxPackets5, $_.CuTotal24, [int]([int64]$_.Uptime / 60), $q }) -join ' | '
Write-AppLog 'metricas' $metrics

$space = $cfg.google.alertSpace

if ($Teste) {
    Send-ChatMessage $cfg $space (Format-ApList '**Teste do monitor de WiFi - situacao atual:**' $aps)
    Write-AppLog 'checagem' 'Mensagem de teste enviada.'
    exit 0
}

$business = Test-BusinessHours $cfg $now

# Vigia do ouvinte de comandos: ele grava um sinal de vida a cada minuto em estado-ouvinte.json.
$vigia = $state['_vigia']
if (-not ($vigia -is [hashtable])) { $vigia = @{} }
$watchActions = @()
try {
    $beat = (Read-JsonState 'estado-ouvinte.json')['_ouvinte']
    $maxListener = if ($cfg.watchdog -and $null -ne $cfg.watchdog.listenerMaxMinutes) { [int]$cfg.watchdog.listenerMaxMinutes } else { 10 }
    if ($beat -and $beat.lastBeat -and $cfg.watchdog.enabled -ne $false) {
        $since = Format-When ([datetime]$beat.lastBeat) $now
        $txt = Update-Watchdog $vigia 'listenerAlerted' (Test-StaleBeat $beat.lastBeat $now $maxListener) `
            "**Ouvinte de comandos parado**: o app nao responde aos comandos do Chat (status, reiniciar) desde $since. Os alertas continuam funcionando.`n`n- Verifique a tarefa `"MonitorWifi - Comandos Chat`" no servidor e o log logs\comandos-AAAA-MM.log." `
            '**Ouvinte de comandos voltou**: o app voltou a responder aos comandos do Chat.'
        if ($txt) { $watchActions += @{ Kind = 'watch'; Text = $txt; Key = 'listenerAlerted' } }
    }
} catch { Write-AppLog 'checagem' "Aviso: nao foi possivel ler estado-ouvinte.json: $($_.Exception.Message)" }
$state['_vigia'] = $vigia

# Reinicios desde a checagem anterior (antes dos alertas, para o aviso sair primeiro).
$chatRestarts = @{}
try { $chatRestarts = Read-JsonState 'reinicios-chat.json' } catch { Write-AppLog 'checagem' "Aviso: nao foi possivel ler reinicios-chat.json: $($_.Exception.Message)" }
$restarts = Get-RestartActions $cfg $state $aps $now $chatRestarts
$offline = Get-OfflineActions $cfg $state $data.Devices $now $business

$actions = @($watchActions) + @($restarts) + @($offline) + @(Get-AlertActions $cfg $state $aps $now $business) + @(Get-DisconnectActions $cfg $state $dropStats $aps $now $business) + @(Get-SaturationActions $cfg $state $aps $now $business)
Update-WeeklyStats $state $aps $now $business
$summary = Get-WeeklySummaryAction $cfg $state $aps $now
if ($summary) { $actions += $summary }

foreach ($a in $actions) {
    switch ($a.Kind) {
        'log' { Write-AppLog 'checagem' $a.Text }
        'disconnects' {
            Write-AppLog 'checagem' ("QUEDAS: {0}" -f ($a.Text -replace "`n+", ' '))
            if ($a.Alert) {
                try { Send-ChatMessage $cfg $space $a.Text }
                catch {
                    # Tenta de novo na proxima checagem (so o primeiro alerta; lembretes e normalizacao seguem o ciclo).
                    $q = $state[$a.Ap.Mac]['quedas']
                    if ($a.Text -like '**Alerta*' -and $q -is [hashtable]) { $q.active = $false; $q.lastAlert = $null }
                    Write-AppLog 'checagem' "ERRO ao enviar aviso de quedas de $($a.Ap.Name): $($_.Exception.Message)"
                }
            }
        }
        'saturation' {
            Write-AppLog 'saturacao' $a.Text
            if ($a.Alert) {
                try { Send-ChatMessage $cfg $space $a.Text } catch { Write-AppLog 'checagem' "ERRO ao enviar aviso de canal saturado: $($_.Exception.Message)" }
            }
        }
        { $_ -in 'restart', 'offline', 'summary', 'watch' } {
            try {
                Send-ChatMessage $cfg $space $a.Text
                Write-AppLog 'checagem' ("AVISO ({0}): {1}" -f $a.Kind, ($a.Text -replace "`n+", ' '))
            } catch {
                if ($a.Kind -eq 'watch') { $vigia[$a.Key] = -not $vigia[$a.Key] }   # tenta de novo na proxima
                if ($a.Kind -eq 'offline' -and $a.Ap -and $state[$a.Ap.mac] -and $a.Text -like '**Alerta*') { $state[$a.Ap.mac].offlineAlerted = $false; $state[$a.Ap.mac].lastOfflineAlert = $null }
                Write-AppLog 'checagem' "ERRO ao enviar aviso ($($a.Kind)): $($_.Exception.Message)"
            }
        }
        'alert' {
            try {
                Send-ChatMessage $cfg $space $a.Text
                Write-AppLog 'checagem' "ALERTA enviado: $(Format-ApLine $a.Ap) silencioso=$($a.Ap.SilentRadio) fortes5G=$($a.Ap.Strong24Dual)"
            } catch {
                # Nao conta como enviado: tenta de novo na proxima checagem.
                $state[$a.Ap.Mac].alerted = $false
                $state[$a.Ap.Mac].lastAlert = $null
                Write-AppLog 'checagem' "ERRO ao enviar alerta de $($a.Ap.Name): $($_.Exception.Message)"
            }
        }
        'normal' {
            try {
                Send-ChatMessage $cfg $space $a.Text
                Write-AppLog 'checagem' "NORMALIZADO: $(Format-ApLine $a.Ap)"
            } catch {
                Write-AppLog 'checagem' "ERRO ao enviar normalizacao de $($a.Ap.Name): $($_.Exception.Message)"
            }
        }
    }
}

$state['_meta'] = @{ lastRun = $now.ToString('o') }
Write-JsonState $stateFile $state
