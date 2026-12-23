<#
.SYNOPSIS
    Recebe comandos enviados ao app do Google Chat (via Cloud Pub/Sub) e responde.
.DESCRIPTION
    Comandos (no espaco, mencione o app antes; em conversa direta, basta escrever):
      ajuda                 - lista os comandos
      status                - clientes em 2,4 e 5 GHz por AP
      reiniciar <AP>        - pede confirmacao para reiniciar o AP (ex.: reiniciar recepcao)
      confirmar <codigo>    - confirma o reinicio pedido
      resumo                - resumo da semana ate agora
      saturacao             - ocorrencias de canal saturado nos ultimos 7 dias
    Tambem grava um sinal de vida (estado-ouvinte.json) a cada minuto e avisa no espaco de
    alertas se a checagem dos APs parar.
    Quem pode usar: qualquer membro do espaco de alertas (google.alertSpace), quando
    allowAlertSpaceMembers = true; em conversa direta ou em outros espacos, so os e-mails
    listados em allowedUsers.
    Fica rodando continuamente (tarefa agendada iniciada com o Windows).
#>
param([switch]$UmaVez)

. "$PSScriptRoot\common.ps1"

$script:Pending = @{}      # codigo -> @{ Mac; Name; User; Expires }
$script:LastRestart = @{}  # mac -> datetime

function Remove-Diacritics([string]$Text) {
    $norm = $Text.Normalize([Text.NormalizationForm]::FormD)
    $sb = New-Object Text.StringBuilder
    foreach ($ch in $norm.ToCharArray()) {
        if ([Globalization.CharUnicodeInfo]::GetUnicodeCategory($ch) -ne [Globalization.UnicodeCategory]::NonSpacingMark) { [void]$sb.Append($ch) }
    }
    return $sb.ToString()
}

function Get-ApKey([string]$Name) {
    $k = (Remove-Diacritics $Name).ToLowerInvariant().Trim()
    return ($k -replace '\s+', ' ')
}

function Find-Ap($Aps, [string]$Query) {
    $q = Get-ApKey $Query
    $exact = @($Aps | Where-Object { (Get-ApKey $_.Name) -eq $q })
    if ($exact.Count -eq 1) { return $exact }
    return @($Aps | Where-Object { (Get-ApKey $_.Name).Contains($q) })
}

# Autorizado se: a mensagem veio do espaco de alertas e a opcao allowAlertSpaceMembers esta
# ligada (so membros conseguem escrever no espaco); ou o e-mail esta em allowedUsers.
function Test-ChatUserAllowed($Config, $Info) {
    if (-not $Info.User) { return $false }
    $alertSpace = [string]$Config.google.alertSpace
    if ($Config.allowAlertSpaceMembers -eq $true -and $alertSpace -and $Info.Space -eq $alertSpace) { return $true }
    $allowed = @($Config.allowedUsers | ForEach-Object { $_.ToLowerInvariant() })
    return ($allowed -contains $Info.User.ToLowerInvariant())
}

$script:HelpText = @'
Comandos (digite / no espaco para ver a lista; nao precisa mencionar o app):
- /status: clientes em 2,4 e 5 GHz por AP
- /reiniciar <AP>: pede confirmacao para reiniciar (ex.: /reiniciar recepcao)
- /confirmar <codigo>: confirma o reinicio, alternativa ao botao
- /resumo: resumo da semana ate agora (travamentos, reinicios, uso dos canais)
- /saturacao: ocorrencias de canal saturado nos ultimos 7 dias
- /ajuda: esta mensagem
'@

# Ocorrencias de canal saturado registradas pela checagem (logs\saturacao-AAAA-MM.log).
function Format-SaturationReport([datetime]$Now) {
    $lines = @(Read-RecentLogLines 'saturacao' $Now 7 15)
    if ($lines.Count -eq 0) { return 'Nenhuma ocorrencia de canal saturado nos ultimos 7 dias.' }
    $items = $lines | ForEach-Object { '- ' + $_.Time.ToString('dd/MM HH:mm') + ' ' + $_.Text }
    return "**Canal saturado nos ultimos 7 dias** (ate 15 registros mais recentes):`n`n" + ($items -join "`n")
}

# Resumo parcial da semana (o mesmo que a checagem envia toda segunda).
function Format-PartialSummary([scriptblock]$GetAps, [datetime]$Now) {
    $w = (Read-JsonState 'estado-checagem.json')['_semana']
    if (-not ($w -is [hashtable]) -or -not $w.start) { return 'Ainda nao ha dados para o resumo. Aguarde algumas checagens.' }
    $aps = @(& $GetAps)
    return (Format-WeeklySummary $w $aps 'Resumo parcial do WiFi' ([datetime]$w.start) $Now)
}

# Sinal de vida do ouvinte (lido pela checagem) e vigia da checagem: se ela atrasar, avisa no
# espaco de alertas uma vez e avisa de novo quando voltar. $Send recebe o texto a enviar.
function Invoke-ListenerHeartbeat($Config, [datetime]$Now, [scriptblock]$Send) {
    $file = 'estado-ouvinte.json'
    $st = @{}
    try { $st = Read-JsonState $file } catch { }
    $ov = $st['_ouvinte']
    if (-not ($ov -is [hashtable])) { $ov = @{} }
    $ov.lastBeat = $Now.ToString('o')
    if ($Config.watchdog.enabled -ne $false) {
        $meta = $null
        try { $meta = (Read-JsonState 'estado-checagem.json')['_meta'] } catch { }
        if ($meta -and $meta.lastRun) {
            $last = [datetime]$meta.lastRun
            $stale = Test-StaleBeat $meta.lastRun $Now (Get-CheckerMaxGap $Config $last $Now)
            $err = Get-LastLogError 'checagem' $Now
            $errTxt = if ($err) { $err } else { 'nenhum' }
            $txt = Update-Watchdog $ov 'checkerAlerted' $stale `
                ("**Monitor parado**: a ultima checagem dos APs foi em $(Format-When $last $Now) (ha $(Format-Minutes ($Now - $last).TotalMinutes)). Enquanto isso, travamentos e APs fora do ar nao sao verificados.`n`n" +
                 "- Ultimo erro registrado: $errTxt`n- Verifique a tarefa `"MonitorWifi - Checagem 5 GHz`" no servidor e se ele acessa a controladora.") `
                "**Monitor voltou**: as checagens dos APs voltaram ao normal (ultima em $(Format-When $last $Now))."
            if ($txt) {
                try { & $Send $txt } catch {
                    $ov.checkerAlerted = -not $ov.checkerAlerted   # tenta de novo no proximo minuto
                    Write-AppLog 'comandos' "ERRO ao enviar aviso do vigia: $($_.Exception.Message)"
                }
            }
        }
    }
    $st['_ouvinte'] = $ov
    Write-JsonState $file $st
}

# Executa (ou cancela) um pedido de reinicio pelo codigo. Devolve @{ Ok; Close; Text }:
# Close = o pedido terminou (os botoes do cartao podem sumir); Text = mensagem ao usuario.
# Registra o reinicio pedido pelo Chat em reinicios-chat.json. A checagem le esse arquivo para
# avisar "reiniciado pelo Chat" em vez de "reiniciado fora do Chat".
function Save-ChatRestart([string]$Mac, [string]$Name, [string]$UserId, [datetime]$Now) {
    try {
        $file = 'reinicios-chat.json'
        $all = Read-JsonState $file
        foreach ($k in @($all.Keys)) {
            if (-not $all[$k].time -or ([datetime]$all[$k].time) -lt $Now.AddDays(-2)) { $all.Remove($k) }
        }
        $all[$Mac] = @{ time = $Now.ToString('o'); user = $UserId; name = $Name }
        Write-JsonState $file $all
    } catch {
        Write-AppLog 'comandos' "Aviso: nao foi possivel gravar reinicios-chat.json: $($_.Exception.Message)"
    }
}

# Minutos desde que o AP ligou, ou $null se a controladora nao informou.
function Get-ApUptimeMinutes($Ap) {
    if ($null -eq $Ap -or $null -eq $Ap.Uptime) { return $null }
    return [Math]::Floor([int64]$Ap.Uptime / 60)
}

function Complete-RestartRequest($Info, [string]$Code, [bool]$Cancel, [scriptblock]$DoRestart, [datetime]$Now, [scriptblock]$GetAps = $null) {
    $p = $script:Pending[$Code]
    if (-not $p -or $p.Expires -lt $Now) {
        $script:Pending.Remove($Code)
        return @{ Ok = $false; Close = $true; Text = 'Pedido de reinicio invalido ou expirado. Peca o reinicio de novo.' }
    }
    if ($p.User -ne $Info.User.ToLowerInvariant()) {
        return @{ Ok = $false; Close = $false; Text = 'Somente quem pediu o reinicio pode confirmar ou cancelar.' }
    }
    $script:Pending.Remove($Code)
    if ($Cancel) {
        return @{ Ok = $true; Close = $true; Text = "Reinicio de **$($p.Name)** cancelado." }
    }
    # Confere de novo na controladora: se o AP reiniciou depois do pedido (ex.: alguem
    # reiniciou pela controladora) ou esta fora do ar, nao reinicia outra vez.
    if ($GetAps) {
        $cur = @(& $GetAps) | Where-Object { $_.Mac -eq $p.Mac } | Select-Object -First 1
        if (-not $cur) {
            return @{ Ok = $false; Close = $true; Text = "**$($p.Name)** esta fora do ar agora (pode estar reiniciando). Reinicio nao enviado; confira em alguns minutos com o comando status." }
        }
        $up = Get-ApUptimeMinutes $cur
        if ($null -ne $up -and $p.Created -and $up -lt ($Now - $p.Created).TotalMinutes) {
            return @{ Ok = $false; Close = $true; Text = "**$($p.Name)** ja foi reiniciado depois do pedido (ligado ha $up min), provavelmente pela controladora. Reinicio nao enviado, para nao reiniciar de novo." }
        }
    }
    & $DoRestart $p.Mac
    $script:LastRestart[$p.Mac] = $Now
    Save-ChatRestart $p.Mac $p.Name ([string]$Info.UserId) $Now
    return @{ Ok = $true; Close = $true; Text = "Reinicio enviado para **$($p.Name)**. Ele deve voltar em cerca de 2 minutos." }
}

# Processa um evento ja normalizado e devolve a resposta:
#   [string]                        -> mensagem nova no espaco
#   @{ Text; Cards }                -> mensagem nova com os botoes de confirmacao
#   @{ UpdateText }                 -> substitui o cartao clicado por esse texto (botoes somem)
#   $null                           -> nada a responder
# $GetAps e $DoRestart sao scriptblocks para permitir teste sem a controladora.
function Invoke-ChatCommand($Config, $Info, [scriptblock]$GetAps, [scriptblock]$DoRestart, [datetime]$Now = (Get-Date)) {
    if ($Info.Type -eq 'ADDED_TO_SPACE') {
        return "Ola! Sou o monitor de WiFi. O identificador deste espaco e: $($Info.Space)`n`nPara receber os alertas aqui, coloque esse valor em google.alertSpace no config.json.`n`n$script:HelpText"
    }
    if ($Info.Type -ne 'MESSAGE' -and $Info.Type -ne 'CARD_CLICKED') { return $null }

    if (-not (Test-ChatUserAllowed $Config $Info)) {
        return 'Usuario nao autorizado a usar este app.'
    }

    if ($Info.Type -eq 'CARD_CLICKED') {
        if ($Info.Action -ne 'confirmRestart' -and $Info.Action -ne 'cancelRestart') { return $null }
        $who = if ($Info.UserId -match '^users/') { " (por <$($Info.UserId)>)" } else { '' }
        $res = Complete-RestartRequest $Info ([string]$Info.Params['code']) ($Info.Action -eq 'cancelRestart') $DoRestart $Now $GetAps
        if ($res.Close) { return @{ UpdateText = $res.Text + $who } }
        return $res.Text
    }

    $text = (Remove-Diacritics $Info.Text).Trim() -replace '^/', ''
    $lower = $text.ToLowerInvariant()

    if ($lower -eq '' -or $lower -eq 'ajuda' -or $lower -eq 'help') { return $script:HelpText }

    if ($lower -eq 'status') {
        $aps = @(& $GetAps)
        return (Format-ApList '**Situacao atual:**' $aps)
    }

    if ($lower -eq 'resumo') { return (Format-PartialSummary $GetAps $Now) }

    if ($lower -eq 'saturacao' -or $lower -eq 'saturado') { return (Format-SaturationReport $Now) }

    if ($lower -match '^reiniciar\s+(.+)$') {
        $query = $Matches[1]
        $aps = @(& $GetAps)
        $found = @(Find-Ap $aps $query)
        if ($found.Count -eq 0) { return "Nenhum AP encontrado para '$query'. Use o comando status para ver os nomes." }
        if ($found.Count -gt 1) { return "Mais de um AP corresponde a '$query': " + (($found | ForEach-Object { $_.Name }) -join ', ') + '. Seja mais especifico.' }
        $ap = $found[0]
        $cooldown = [int]$Config.restart.cooldownMinutes
        # O tempo ligado do AP vem da controladora, entao vale para qualquer reinicio recente
        # (pelo Chat, pela controladora ou por falta de energia), mesmo apos o ouvinte reiniciar.
        $up = Get-ApUptimeMinutes $ap
        if ($null -ne $up -and $up -lt $cooldown) {
            return "**$($ap.Name)** foi reiniciado ha $up minutos (pelo Chat, pela controladora ou por falta de energia). Aguarde ate $($Now.AddMinutes($cooldown - $up).ToString('HH:mm')) para pedir de novo."
        }
        if ($script:LastRestart.ContainsKey($ap.Mac) -and ($Now - $script:LastRestart[$ap.Mac]).TotalMinutes -lt $cooldown) {
            return "$($ap.Name) ja foi reiniciado ha menos de $cooldown minutos. Aguarde antes de reiniciar de novo."
        }
        $code = '{0:D4}' -f (Get-Random -Minimum 1000 -Maximum 10000)
        $script:Pending[$code] = @{ Mac = $ap.Mac; Name = $ap.Name; User = $Info.User.ToLowerInvariant(); Created = $Now; Expires = $Now.AddMinutes([int]$Config.restart.confirmTimeoutMinutes) }
        $minutes = $Config.restart.confirmTimeoutMinutes
        $text = "Confirma o reinicio de **$($ap.Name)**? Ele tem $($ap.Clients24) clientes em 2,4 GHz e $($ap.Clients5) em 5 GHz, que ficarao sem WiFi por cerca de 2 minutos.`n`n" +
                "Use os botoes abaixo (validos por $minutes minutos). Somente quem pediu pode confirmar. Alternativa: /confirmar $code"
        return @{ Text = $text; Cards = (New-RestartCard $code) }
    }

    if ($lower -match '^confirmar\s+(\d{4})$') {
        return (Complete-RestartRequest $Info $Matches[1] $false $DoRestart $Now $GetAps).Text
    }

    return "Nao entendi o comando.`n`n$script:HelpText"
}

# A resposta vai como mensagem nova no espaco (visivel direto, sem abrir "respostas"),
# mencionando quem fez o pedido para ficar claro a quem ela se refere.
function Format-ChatReply($Info, [string]$Reply) {
    if (($Info.Type -eq 'MESSAGE' -or $Info.Type -eq 'CARD_CLICKED') -and $Info.UserId -and $Info.UserId -match '^users/') {
        return "<$($Info.UserId)> $Reply"
    }
    return $Reply
}

# Execucao normal (nao roda quando o arquivo e carregado pelos testes).
if ($MyInvocation.InvocationName -ne '.') {
    $cfg = Get-AppConfig
    $getAps = { Connect-Unifi $cfg; try { Get-ApSnapshot $cfg (Get-KnownDualBand) } finally { Disconnect-Unifi } }
    $doRestart = { param($mac) Connect-Unifi $cfg; try { Restart-UnifiAp $mac } finally { Disconnect-Unifi } }
    Write-AppLog 'comandos' 'Ouvinte iniciado.'
    $nextBeat = Get-Date
    $sendAlert = { param($t) Send-ChatMessage $cfg $cfg.google.alertSpace $t; Write-AppLog 'comandos' "VIGIA: $($t -replace "`n+", ' ')" }
    while ($true) {
        if ((Get-Date) -ge $nextBeat) {
            try { Invoke-ListenerHeartbeat $cfg (Get-Date) $sendAlert } catch { Write-AppLog 'comandos' "ERRO no sinal de vida: $($_.Exception.Message)" }
            $nextBeat = (Get-Date).AddMinutes(1)
        }
        try {
            $msgs = Receive-PubSubMessages $cfg
        } catch {
            Write-AppLog 'comandos' "ERRO ao ler Pub/Sub: $($_.Exception.Message)"
            Start-Sleep -Seconds 30
            continue
        }
        $ackIds = @()
        foreach ($m in $msgs) {
            $ackIds += $m.ackId
            try {
                $json = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($m.message.data))
                $info = Get-ChatEventInfo ($json | ConvertFrom-Json)
                $what = if ($info.Type -eq 'CARD_CLICKED') { "botao $($info.Action) codigo $($info.Params['code'])" } else { $info.Text }
                Write-AppLog 'comandos' ("{0} de {1} em {2}: {3}" -f $info.Type, $info.User, $info.Space, $what)
                $reply = Invoke-ChatCommand $cfg $info $getAps $doRestart
                if ($reply -is [string]) {
                    Send-ChatMessage $cfg $info.Space (Format-ChatReply $info $reply)
                } elseif ($reply -and $reply.UpdateText) {
                    try { Update-ChatMessage $cfg $info.MessageName $reply.UpdateText }
                    catch {
                        Write-AppLog 'comandos' "Nao foi possivel atualizar o cartao: $($_.Exception.Message)"
                        Send-ChatMessage $cfg $info.Space $reply.UpdateText
                    }
                    Write-AppLog 'comandos' "RESULTADO: $($reply.UpdateText)"
                } elseif ($reply -and $reply.Cards) {
                    Send-ChatMessage $cfg $info.Space (Format-ChatReply $info $reply.Text) $null $reply.Cards
                }
            } catch {
                Write-AppLog 'comandos' "ERRO ao tratar mensagem: $($_.Exception.Message)"
                try { if ($info -and $info.Space) { Send-ChatMessage $cfg $info.Space (Format-ChatReply $info "Erro ao executar: $($_.Exception.Message)") } } catch { }
            }
        }
        try { Confirm-PubSubMessages $cfg $ackIds } catch { Write-AppLog 'comandos' "ERRO no ack: $($_.Exception.Message)" }
        if ($UmaVez) { break }
        if ($msgs.Count -eq 0) { Start-Sleep -Seconds 2 }
    }
}
