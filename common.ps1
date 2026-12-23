# Funcoes compartilhadas: configuracao, log, UniFi, Google (OAuth, Chat, Pub/Sub).
# Compativel com Windows PowerShell 5.1. Carregado com: . "$PSScriptRoot\common.ps1"

$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$script:BaseDir = $PSScriptRoot

# ---------------------------------------------------------------- configuracao e log

function Resolve-AppPath([string]$Path) {
    if ([IO.Path]::IsPathRooted($Path)) { return $Path }
    return (Join-Path $script:BaseDir $Path)
}

function Get-AppConfig {
    $file = Resolve-AppPath 'config.json'
    if (-not (Test-Path $file)) { throw "Arquivo config.json nao encontrado em $script:BaseDir (copie config.example.json)." }
    $text = [IO.File]::ReadAllText($file, [Text.Encoding]::UTF8)
    return ($text | ConvertFrom-Json)
}

function Write-AppLog([string]$Name, [string]$Message) {
    $dir = Resolve-AppPath 'logs'
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir | Out-Null }
    $file = Join-Path $dir ("{0}-{1}.log" -f $Name, (Get-Date -Format 'yyyy-MM'))
    $line = "{0} {1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Message
    [IO.File]::AppendAllText($file, $line + [Environment]::NewLine, [Text.Encoding]::UTF8)
}

function ConvertTo-Hashtable($Object) {
    $h = @{}
    if ($null -eq $Object) { return $h }
    foreach ($p in $Object.PSObject.Properties) { $h[$p.Name] = $p.Value }
    return $h
}

# Converte o resultado de ConvertFrom-Json em hashtables em todos os niveis (o estado tem
# estruturas aninhadas, como o resumo semanal e a saturacao por faixa).
function ConvertTo-HashtableDeep($Object) {
    if ($null -eq $Object) { return $null }
    if ($Object -is [Management.Automation.PSCustomObject]) {
        $h = @{}
        foreach ($p in $Object.PSObject.Properties) { $h[$p.Name] = ConvertTo-HashtableDeep $p.Value }
        return $h
    }
    if ($Object -is [Collections.IList]) { return , @($Object | ForEach-Object { ConvertTo-HashtableDeep $_ }) }
    return $Object
}

function Read-JsonState([string]$Name) {
    $file = Resolve-AppPath $Name
    if (-not (Test-Path $file)) { return @{} }
    $obj = [IO.File]::ReadAllText($file, [Text.Encoding]::UTF8) | ConvertFrom-Json
    $state = @{}
    if ($null -eq $obj) { return $state }
    foreach ($p in $obj.PSObject.Properties) {
        $v = ConvertTo-HashtableDeep $p.Value
        $state[$p.Name] = if ($v -is [hashtable]) { $v } else { @{} }
    }
    return $state
}

# Grava num arquivo temporario e troca de uma vez, para o outro script (checagem ou ouvinte)
# nunca ler um arquivo pela metade.
function Write-JsonState([string]$Name, [hashtable]$State) {
    $file = Resolve-AppPath $Name
    $json = $State | ConvertTo-Json -Depth 10
    $tmp = "$file.tmp"
    [IO.File]::WriteAllText($tmp, $json, [Text.Encoding]::UTF8)
    if (Test-Path $file) { [IO.File]::Replace($tmp, $file, [NullString]::Value) } else { [IO.File]::Move($tmp, $file) }
}

# Ultimas linhas de um log (logs\<Nome>-AAAA-MM.log) dos ultimos $Days dias, do mes atual e do
# anterior. Devolve objetos @{ Time; Text } do mais antigo para o mais recente.
function Read-RecentLogLines([string]$Name, [datetime]$Now, [int]$Days = 7, [int]$Max = 15, [string]$Pattern = '') {
    $dir = Resolve-AppPath 'logs'
    $out = @()
    foreach ($m in @($Now.AddMonths(-1), $Now)) {
        $file = Join-Path $dir ("{0}-{1}.log" -f $Name, $m.ToString('yyyy-MM'))
        if (-not (Test-Path $file)) { continue }
        foreach ($line in [IO.File]::ReadAllLines($file, [Text.Encoding]::UTF8)) {
            if ($line.Length -lt 20) { continue }
            $t = [datetime]::MinValue
            if (-not [datetime]::TryParseExact($line.Substring(0, 19), 'yyyy-MM-dd HH:mm:ss', [Globalization.CultureInfo]::InvariantCulture, 'None', [ref]$t)) { continue }
            if ($t -lt $Now.AddDays(-$Days) -or $t -gt $Now.AddMinutes(1)) { continue }
            $text = $line.Substring(20)
            if ($Pattern -and $text -notmatch $Pattern) { continue }
            $out += [pscustomobject]@{ Time = $t; Text = $text }
        }
    }
    return @($out | Select-Object -Last $Max)
}

# Ultima linha de erro registrada num log (para explicar por que o monitor parou).
function Get-LastLogError([string]$Name, [datetime]$Now) {
    $lines = @(Read-RecentLogLines $Name $Now 2 1 'ERRO')
    if ($lines.Count -eq 0) { return $null }
    return ("{0} {1}" -f $lines[0].Time.ToString('dd/MM HH:mm'), $lines[0].Text)
}

function Test-BusinessHours($Config, [datetime]$When = (Get-Date)) {
    $bh = $Config.detection.businessHours
    if (@($Config.detection.holidays) -contains $When.ToString('yyyy-MM-dd')) { return $false }
    $day = [int]$When.DayOfWeek   # 0 = domingo
    if (@($bh.days) -notcontains $day) { return $false }
    return ($When.Hour -ge [int]$bh.start -and $When.Hour -lt [int]$bh.end)
}

# No expediente roda sempre (a tarefa dispara a cada 5 min). Fora dele (noite, fim de semana,
# feriado) roda so uma vez a cada offHoursIntervalMinutes, contando da ultima checagem feita.
function Test-ShouldRunNow($Config, [hashtable]$State, [datetime]$Now = (Get-Date)) {
    if (Test-BusinessHours $Config $Now) { return $true }
    $meta = $State['_meta']
    if (-not $meta -or -not $meta.lastRun) { return $true }
    $interval = [int]$Config.detection.offHoursIntervalMinutes
    # Folga de 2 min porque a tarefa dispara a cada 5 min e pode atrasar alguns segundos.
    return (($Now - [datetime]$meta.lastRun).TotalMinutes -ge ($interval - 2))
}

# ---------------------------------------------------------------- HTTP com JSON em UTF-8

function Invoke-JsonRequest {
    param(
        [Parameter(Mandatory)] [string]$Method,
        [Parameter(Mandatory)] [string]$Uri,
        $Body = $null,
        [hashtable]$Headers = @{},
        $WebSession = $null,
        [int]$TimeoutSec = 60
    )
    $params = @{ Method = $Method; Uri = $Uri; Headers = $Headers; UseBasicParsing = $true; TimeoutSec = $TimeoutSec }
    if ($null -ne $WebSession) { $params.WebSession = $WebSession }
    if ($null -ne $Body) {
        $json = $Body | ConvertTo-Json -Depth 30 -Compress
        $params.Body = [Text.Encoding]::UTF8.GetBytes($json)
        $params.ContentType = 'application/json; charset=utf-8'
    }
    return Invoke-RestMethod @params
}

# ---------------------------------------------------------------- certificado da controladora (pinning)

if (-not ('UnifiCertPin' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Net;
using System.Net.Security;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;

public static class UnifiCertPin
{
    private static string _host;
    private static string _sha256;

    public static void Enable(string host, string sha256)
    {
        _host = host;
        _sha256 = (sha256 ?? "").Replace(":", "").Replace(" ", "").ToUpperInvariant();
        ServicePointManager.ServerCertificateValidationCallback = Validate;
    }

    public static string Sha256Of(X509Certificate cert)
    {
        using (var sha = SHA256.Create())
        {
            return BitConverter.ToString(sha.ComputeHash(cert.GetRawCertData())).Replace("-", "");
        }
    }

    private static bool Validate(object sender, X509Certificate cert, X509Chain chain, SslPolicyErrors errors)
    {
        var req = sender as HttpWebRequest;
        string host = req != null ? req.RequestUri.Host : null;
        if (host != null && string.Equals(host, _host, StringComparison.OrdinalIgnoreCase))
        {
            // Controladora com certificado autoassinado: aceita somente o certificado fixado.
            return cert != null && _sha256.Length == 64 && Sha256Of(cert) == _sha256;
        }
        // Demais sites (Google): validacao normal.
        return errors == SslPolicyErrors.None;
    }
}
'@
}

function Get-RemoteCertSha256([string]$HostName, [int]$Port) {
    $tcp = New-Object Net.Sockets.TcpClient($HostName, $Port)
    try {
        # So le o certificado (para o usuario conferir); nenhum dado e enviado nessa conexao.
        $script:CapturedSha = $null
        $cb = [Net.Security.RemoteCertificateValidationCallback] { param($s, $c, $ch, $e) $script:CapturedSha = [UnifiCertPin]::Sha256Of($c); return $true }
        $ssl = New-Object Net.Security.SslStream($tcp.GetStream(), $false, $cb)
        try { $ssl.AuthenticateAsClient($HostName) } finally { $ssl.Dispose() }
        return $script:CapturedSha
    } finally { $tcp.Close() }
}

# ---------------------------------------------------------------- UniFi Network (controladora local)

function Connect-Unifi($Config) {
    $base = $Config.unifi.baseUrl.TrimEnd('/')
    $uri = [Uri]$base
    [UnifiCertPin]::Enable($uri.Host, $Config.unifi.certSha256)
    $cred = Import-Clixml (Resolve-AppPath $Config.unifi.credentialFile)
    # A janela de credenciais do Windows pode gravar "\usuario" ou "MAQUINA\usuario"; a controladora quer so "usuario".
    $userName = $cred.UserName -replace '^[^\\]*\\', ''
    $body = @{ username = $userName; password = $cred.GetNetworkCredential().Password; remember = $false }
    $session = New-Object Microsoft.PowerShell.Commands.WebRequestSession
    $null = Invoke-JsonRequest -Method Post -Uri "$base/api/login" -Body $body -WebSession $session
    $script:Unifi = @{ Base = $base; Site = $Config.unifi.site; Session = $session }
}

function Invoke-UnifiApi([string]$Method, [string]$Path, $Body = $null) {
    if (-not $script:Unifi) { throw 'Chame Connect-Unifi antes.' }
    $headers = @{}
    $csrf = $script:Unifi.Session.Cookies.GetCookies([Uri]$script:Unifi.Base)['csrf_token']
    if ($csrf) { $headers['X-Csrf-Token'] = $csrf.Value }
    $resp = Invoke-JsonRequest -Method $Method -Uri ($script:Unifi.Base + $Path) -Body $Body -Headers $headers -WebSession $script:Unifi.Session
    return $resp.data
}

function Disconnect-Unifi {
    if ($script:Unifi) {
        try { $null = Invoke-UnifiApi Post '/api/logout' @{} } catch { }
        $script:Unifi = $null
    }
}

function Get-UnifiData {
    $site = $script:Unifi.Site
    return @{
        Devices = @(Invoke-UnifiApi Get "/api/s/$site/stat/device")
        Clients = @(Invoke-UnifiApi Get "/api/s/$site/stat/sta")
    }
}

# Lista de aparelhos ja vistos em 5 GHz, aprendida pela checagem (estado-checagem.json).
function Get-KnownDualBand {
    try {
        $mem = (Read-JsonState 'estado-checagem.json')['_dualband']
        if ($mem -is [hashtable]) { return $mem }
    } catch { }
    return $null
}

function Get-ApSnapshot($Config, [hashtable]$KnownDualBand = $null) {
    $data = Get-UnifiData
    return (Measure-ApSnapshot -Config $Config -Devices $data.Devices -Clients $data.Clients -KnownDualBand $KnownDualBand)
}

# Cliente com mais trafego (download + upload) numa lista de clientes, ou $null.
function Get-TopClient($Clients) {
    $best = $null; $bestRate = 0
    foreach ($c in @($Clients)) {
        $rate = [double]$c.'tx_bytes-r' + [double]$c.'rx_bytes-r'
        if ($rate -gt $bestRate) { $best = $c; $bestRate = $rate }
    }
    if (-not $best) { return $null }
    $name = if ($best.hostname) { $best.hostname } elseif ($best.name) { $best.name } else { $best.mac }
    return [pscustomobject]@{ Name = [string]$name; Rate = $bestRate }
}

# Taxa em bytes/s no formato brasileiro: "850 KB/s" ou "1,9 MB/s".
function Format-Rate([double]$BytesPerSec) {
    $kb = $BytesPerSec / 1024
    if ($kb -lt 1024) { return ('{0} KB/s' -f [Math]::Round($kb)) }
    return (([Math]::Round($kb / 1024, 1)).ToString([Globalization.CultureInfo]'pt-BR') + ' MB/s')
}

# Separada de Get-ApSnapshot para poder ser testada com dados de exemplo.
# $KnownDualBand: MACs ja vistos em 5 GHz (aprendidos pelo monitor). Quando informado, a regra
# de clientes so conta, no 2,4 GHz, os aparelhos dessa lista; quem so funciona em 2,4 GHz
# (ex.: celulares antigos) nao conta. Sem a lista ($null), conta todos.
function Measure-ApSnapshot($Config, $Devices, $Clients, [hashtable]$KnownDualBand = $null) {
    $exclude = @($Config.excludeAps)
    $strong = [int]$Config.detection.strongSignalDbm
    $minStrong = [int]$Config.detection.minStrongClients24
    $result = @()
    foreach ($d in $Devices) {
        if ($d.type -ne 'uap' -or [int]$d.state -ne 1 -or $exclude -contains $d.name) { continue }
        $na = @($d.radio_table | Where-Object { $_.radio -eq 'na' }) | Select-Object -First 1
        if (-not $na -or $na.tx_power_mode -eq 'disabled') { continue }
        $naStats = @($d.radio_table_stats | Where-Object { $_.radio -eq 'na' }) | Select-Object -First 1
        $mine = @($Clients | Where-Object { -not $_.is_wired -and $_.ap_mac -eq $d.mac })
        $c24 = @($mine | Where-Object { $_.radio -eq 'ng' })
        $c5 = @($mine | Where-Object { $_.radio -eq 'na' })
        $c24strong = @($c24 | Where-Object { $_.signal -ne $null -and [int]$_.signal -ge $strong })
        $c24dual = if ($null -ne $KnownDualBand) { @($c24strong | Where-Object { $_.mac -and $KnownDualBand.ContainsKey(([string]$_.mac).ToLowerInvariant()) }) } else { $c24strong }
        $ng = @($d.radio_table | Where-Object { $_.radio -eq 'ng' }) | Select-Object -First 1
        $ngStats = @($d.radio_table_stats | Where-Object { $_.radio -eq 'ng' }) | Select-Object -First 1
        $ngOn = $ng -and $ng.tx_power_mode -ne 'disabled' -and $ngStats -and $null -ne $ngStats.cu_total
        $result += [pscustomobject]@{
            Name        = $d.name
            Mac         = $d.mac
            Version     = [string]$d.version
            Uptime      = if ($null -ne $d.uptime) { [int64]$d.uptime } else { $null }
            Channel24   = if ($ngOn) { $ngStats.channel } else { $null }
            CuTotal24   = if ($ngOn) { [int]$ngStats.cu_total } else { $null }
            CuSelf24    = if ($ngOn) { [int]$ngStats.cu_self_tx + [int]$ngStats.cu_self_rx } else { $null }
            Top24       = Get-TopClient $c24
            Top5        = Get-TopClient $c5
            CuSelf5     = if ($naStats -and $null -ne $naStats.cu_self_tx) { [int]$naStats.cu_self_tx + [int]$naStats.cu_self_rx } else { $null }
            Clients24   = $c24.Count
            Strong24    = $c24strong.Count
            Strong24Dual = @($c24dual).Count
            Clients5    = $c5.Count
            Channel5    = if ($naStats) { $naStats.channel } else { $na.channel }
            TxPackets5  = if ($naStats) { $naStats.tx_packets } else { $null }
            CuTotal5    = if ($naStats) { $naStats.cu_total } else { $null }
            CuSelfTx5   = if ($naStats) { $naStats.cu_self_tx } else { $null }
            CuSelfRx5   = if ($naStats) { $naStats.cu_self_rx } else { $null }
            # Radio funcionando transmite anuncios da rede o tempo todo, mesmo sem clientes
            # (tempo de transmissao proprio de 2% a 4% nos APs vazios). 0% e 0% = radio mudo.
            SilentRadio = ($naStats -and $naStats.cu_self_tx -ne $null -and [int]$naStats.cu_self_tx -eq 0 -and [int]$naStats.cu_self_rx -eq 0)
            Suspect     = ($c5.Count -eq 0 -and @($c24dual).Count -ge $minStrong)
        }
    }
    return $result
}

# Aprende quais aparelhos funcionam em 5 GHz: guarda em $State['_dualband'] o MAC e a data de
# cada cliente visto em 5 GHz e esquece quem nao aparece ha mais de $Days dias.
function Update-DualBandMemory([hashtable]$State, $Clients, [datetime]$Now, [int]$Days = 30) {
    $mem = $State['_dualband']
    if (-not ($mem -is [hashtable])) { $mem = @{} }
    $today = $Now.ToString('yyyy-MM-dd')
    foreach ($c in @($Clients)) {
        if ($c.radio -eq 'na' -and -not $c.is_wired -and $c.mac) { $mem[([string]$c.mac).ToLowerInvariant()] = $today }
    }
    $limit = $Now.Date.AddDays(-$Days)
    foreach ($k in @($mem.Keys)) {
        $seen = [datetime]::MinValue
        if (-not [datetime]::TryParseExact([string]$mem[$k], 'yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture, 'None', [ref]$seen) -or $seen -lt $limit) { $mem.Remove($k) }
    }
    $State['_dualband'] = $mem
    return $mem
}

# Detecta APs reiniciados desde a checagem anterior (o tempo ligado diminuiu) e monta o aviso.
# $ChatRestarts: reinicios pedidos pelo Chat (arquivo reinicios-chat.json, gravado pelo ouvinte),
# para separar "reiniciado pelo Chat" de "reiniciado fora do Chat" (controladora, energia etc.).
function Get-RestartActions($Config, [hashtable]$State, $Aps, [datetime]$Now, [hashtable]$ChatRestarts = @{}) {
    $cooldown = [int]$Config.restart.cooldownMinutes
    $actions = @()
    foreach ($ap in $Aps) {
        if ($null -eq $ap.Uptime) { continue }
        $s = $State[$ap.Mac]
        if (-not $s) { $s = @{} }
        $prev = $s.lastUptime
        # AP que estava em alerta de "fora do ar": o aviso de volta sai por Get-OfflineActions.
        if ($null -ne $prev -and [int64]$ap.Uptime -lt [int64]$prev -and $s.offlineAlerted) {
            Add-WeeklyEvent $State $ap.Name 'reinicioFora' $Now
        } elseif ($null -ne $prev -and [int64]$ap.Uptime -lt [int64]$prev) {
            $boot = $Now.AddSeconds(-[int64]$ap.Uptime)
            $chat = $ChatRestarts[$ap.Mac]
            $chatTime = $null
            if ($chat -and $chat.time) { $chatTime = [datetime]$chat.time }
            if ($chatTime -and $chatTime -ge $boot.AddMinutes(-10) -and $chatTime -le $boot.AddMinutes(3)) {
                $who = if ([string]$chat.user -match '^users/') { " (pedido por <$($chat.user)>)" } else { '' }
                $text = "**Reiniciado pelo Chat - $($ap.Name)**: voltou a funcionar, ligado desde $($boot.ToString('HH:mm'))$who. Agora: $($ap.Clients5) clientes em 5 GHz e $($ap.Clients24) em 2,4 GHz."
                Add-WeeklyEvent $State $ap.Name 'reinicioChat' $Now
            } else {
                Add-WeeklyEvent $State $ap.Name 'reinicioFora' $Now
                $text = "**Reiniciado fora do Chat - $($ap.Name)**: o AP reiniciou as $($boot.ToString('HH:mm')) (pela controladora, por falta de energia ou sozinho)."
                $until = $boot.AddMinutes($cooldown)
                if ($until -gt $Now) { $text += " Pedidos de reinicio pelo Chat ficam bloqueados ate $($until.ToString('HH:mm'))." }
                $text += " Agora: $($ap.Clients5) clientes em 5 GHz e $($ap.Clients24) em 2,4 GHz."
            }
            $actions += @{ Kind = 'restart'; Ap = $ap; Text = $text }
        }
        $s.lastUptime = [int64]$ap.Uptime
        $State[$ap.Mac] = $s
    }
    return , $actions
}

# Decide, para cada AP, o que fazer nesta checagem. Atualiza $State e devolve uma lista de
# acoes @{ Kind = 'alert' | 'normal' | 'log'; Ap; Text }.
# Regra 1 (clientes): 0 clientes em 5 GHz e N+ fortes em 2,4 GHz, em consecutiveChecks seguidas.
# Regra 2 (radio mudo): 5 GHz com 0% de transmissao e recepcao proprias, em
#   silentRadio.consecutiveChecks (expediente) ou silentRadio.offHoursConsecutiveChecks (fora).
#   silentRadio.mode = 'log' so registra no log; 'alert' tambem avisa no Chat.
#   Por padrao a regra 1 so vale no expediente (clientRuleBusinessHoursOnly): a noite o 5 GHz
#   fica vazio porque os notebooks desligam, e quem vigia e a regra 2.
# Lembrete: reminderMinutes no expediente; offHoursReminderMinutes fora dele.
function Get-AlertActions($Config, [hashtable]$State, $Aps, [datetime]$Now, [bool]$BusinessHours) {
    $det = $Config.detection
    $needed = [int]$det.consecutiveChecks
    $offReminder = if ($null -ne $det.offHoursReminderMinutes) { [int]$det.offHoursReminderMinutes } else { 120 }
    $reminder = if ($BusinessHours) { [int]$det.reminderMinutes } else { $offReminder }
    $clientRuleActive = $BusinessHours -or ($det.clientRuleBusinessHoursOnly -eq $false)
    $sr = $Config.detection.silentRadio
    # Sem configuracao: ligada em modo registro (so log), com 3 checagens no expediente e 2 fora.
    if (-not $sr) { $sr = [pscustomobject]@{ enabled = $true; mode = 'log'; consecutiveChecks = 3; offHoursConsecutiveChecks = 2 } }
    $srEnabled = ($sr.enabled -eq $true)
    $srMode = if ($srEnabled) { [string]$sr.mode } else { 'off' }
    $srNeeded = if (-not $srEnabled) { [int]::MaxValue } elseif ($BusinessHours) { [int]$sr.consecutiveChecks } else { [int]$sr.offHoursConsecutiveChecks }
    $actions = @()

    foreach ($ap in $Aps) {
        $s = $State[$ap.Mac]
        if (-not $s) { $s = @{} }
        foreach ($k in 'count', 'silentCount') { if ($null -eq $s[$k]) { $s[$k] = 0 } }
        foreach ($k in 'alerted', 'silentLogged') { if ($null -eq $s[$k]) { $s[$k] = $false } }
        $s.name = $ap.Name

        $suspect = $ap.Suspect -and $clientRuleActive
        $s.count = if ($suspect) { [int]$s.count + 1 } else { 0 }
        $s.silentCount = if ($srEnabled -and $ap.SilentRadio) { [int]$s.silentCount + 1 } else { 0 }

        $clientsHit = $suspect -and $s.count -ge $needed
        $silentHit = $srEnabled -and $ap.SilentRadio -and $s.silentCount -ge $srNeeded

        if ($silentHit -and $srMode -eq 'log' -and -not $s.silentLogged) {
            $actions += @{ Kind = 'log'; Ap = $ap; Text = "RADIO MUDO (modo registro, sem alerta): $($ap.Name) - 5 GHz com 0% de transmissao propria em $($s.silentCount) checagens; $($ap.Clients5) clientes em 5 GHz, $($ap.Clients24) em 2,4 GHz" }
            $s.silentLogged = $true
        }
        if (-not $ap.SilentRadio) { $s.silentLogged = $false }

        $inAlert = $clientsHit -or ($silentHit -and $srMode -eq 'alert')
        if ($inAlert) {
            $last = if ($s.lastAlert) { [datetime]$s.lastAlert } else { $null }
            # Folga de 2 min: as checagens podem atrasar alguns segundos (ex.: 60 min fora do
            # expediente com lembrete de 120 min nao pode escorregar para 180 min).
            $due = (-not $s.alerted) -or ($last -and ($Now - $last).TotalMinutes -ge ($reminder - 2))
            if ($due) {
                $prefix = if ($s.alerted) { 'Continua' } else { 'Alerta' }
                if (-not $s.alerted) { Add-WeeklyEvent $State $ap.Name 'travamento' $Now }
                $why = if ($ap.SilentRadio) { "- o radio de 5 GHz nao esta transmitindo nada, nem os anuncios da rede`n" } else { '' }
                $text = "**$prefix - $($ap.Name)**: o radio de 5 GHz parece travado.`n`n" + $why +
                        "- $($ap.Clients5) clientes em 5 GHz (canal $($ap.Channel5))`n" +
                        "- $($ap.Clients24) clientes em 2,4 GHz, $($ap.Strong24Dual) com sinal forte e que costumam usar 5 GHz`n`n" +
                        "Para reiniciar, escreva: /reiniciar $($ap.Name)"
                $actions += @{ Kind = 'alert'; Ap = $ap; Text = $text }
                $s.alerted = $true
                $s.lastAlert = $Now.ToString('o')
            }
        } elseif ($s.alerted -and -not $suspect -and -not $ap.SilentRadio) {
            if ($ap.Suspect -and -not $clientRuleActive) {
                # Alerta da regra de clientes que atravessou o fim do expediente: a noite o 5 GHz
                # vazio e normal, entao encerra o alerta; a regra do radio mudo continua vigiando.
                $text = "**Fim do expediente - $($ap.Name)**: alerta encerrado. O 5 GHz continua sem clientes ($($ap.Clients24) em 2,4 GHz), o que e normal fora do expediente, e o radio esta transmitindo. O monitor segue checando se ele para de transmitir."
            } else {
                $text = "**Normalizado - $($ap.Name)**: $($ap.Clients5) clientes em 5 GHz e $($ap.Clients24) em 2,4 GHz."
            }
            $actions += @{ Kind = 'normal'; Ap = $ap; Text = $text }
            $s.alerted = $false
            $s.lastAlert = $null
        }
        $State[$ap.Mac] = $s
    }
    return , $actions
}

# ---------------------------------------------------------------- AP fora do ar

# APs sem contato com a controladora (estado diferente de "conectado") por offline.minutes
# minutos: alerta, lembrete (mesmo intervalo dos outros alertas) e aviso quando voltar.
# Usa a lista completa de dispositivos, porque Measure-ApSnapshot ignora os APs offline.
function Get-OfflineActions($Config, [hashtable]$State, $Devices, [datetime]$Now, [bool]$BusinessHours) {
    $off = $Config.detection.offline
    if ($off -and $off.enabled -eq $false) { return , @() }
    $limit = if ($off -and $null -ne $off.minutes) { [int]$off.minutes } else { 10 }
    $det = $Config.detection
    $reminder = if ($BusinessHours) { [int]$det.reminderMinutes } elseif ($null -ne $det.offHoursReminderMinutes) { [int]$det.offHoursReminderMinutes } else { 120 }
    $exclude = @($Config.excludeAps)
    $actions = @()
    foreach ($d in $Devices) {
        if ($d.type -ne 'uap' -or $exclude -contains $d.name -or $d.disabled -eq $true) { continue }
        $s = $State[$d.mac]
        if (-not $s) { $s = @{} }
        $s.name = $d.name
        if ([int]$d.state -eq 1) {
            if ($s.offlineAlerted) {
                $since = [datetime]$s.offlineSince
                $extra = ''
                if ($null -ne $d.uptime) {
                    $boot = $Now.AddSeconds(-[int64]$d.uptime)
                    if ($boot -gt $since) { $extra = " O AP reiniciou (ligado desde $($boot.ToString('HH:mm'))), o que indica falta de energia ou do PoE do switch." }
                }
                $actions += @{ Kind = 'offline'; Ap = $d; Text = "**De volta - $($d.name)**: voltou a responder a controladora. Estava fora do ar desde $(Format-When $since $Now).$extra" }
            }
            $s.offlineAlerted = $false; $s.offlineSince = $null; $s.lastOfflineAlert = $null
        } else {
            if (-not $s.offlineSince) {
                $since = $Now
                if ($d.last_seen -and [int64]$d.last_seen -gt 0) {
                    $seen = [DateTimeOffset]::FromUnixTimeSeconds([int64]$d.last_seen).LocalDateTime
                    if ($seen -le $Now) { $since = $seen }
                }
                $s.offlineSince = $since.ToString('o')
            }
            $since = [datetime]$s.offlineSince
            $mins = [Math]::Floor(($Now - $since).TotalMinutes)
            if ($mins -ge $limit) {
                $last = if ($s.lastOfflineAlert) { [datetime]$s.lastOfflineAlert } else { $null }
                $due = (-not $s.offlineAlerted) -or ($last -and ($Now - $last).TotalMinutes -ge ($reminder - 2))
                if ($due) {
                    $prefix = if ($s.offlineAlerted) { 'Continua' } else { 'Alerta' }
                    if (-not $s.offlineAlerted) { Add-WeeklyEvent $State $d.name 'foraDoAr' $Now }
                    $actions += @{ Kind = 'offline'; Ap = $d; Text = "**$prefix - AP fora do ar - $($d.name)**: sem contato com a controladora desde $(Format-When $since $Now) (ha $(Format-Minutes $mins)). Verifique a energia, o cabo e a porta do switch (PoE)." }
                    $s.offlineAlerted = $true
                    $s.lastOfflineAlert = $Now.ToString('o')
                }
            }
        }
        $State[$d.mac] = $s
    }
    return , $actions
}

# "14:05" se for hoje, "02/12 14:05" se for outro dia.
function Format-When([datetime]$When, [datetime]$Now) {
    if ($When.Date -eq $Now.Date) { return $When.ToString('HH:mm') }
    return $When.ToString('dd/MM HH:mm')
}

function Format-Minutes([double]$Minutes) {
    $m = [int][Math]::Floor($Minutes)
    if ($m -lt 60) { return "$m min" }
    $h = [Math]::Floor($m / 60); $r = $m % 60
    if ($r -eq 0) { return "$h h" }
    return "$h h $r min"
}

# ---------------------------------------------------------------- canal saturado

# Canal acima de saturation.thresholdPercent de uso em saturation.consecutiveChecks checagens
# seguidas no expediente. Registra o inicio e o fim de cada ocorrencia em logs\saturacao-AAAA-MM.log
# (modo "log"); no modo "alert", tambem avisa no Chat. Devolve acoes Kind = 'saturation'.
function Get-SaturationActions($Config, [hashtable]$State, $Aps, [datetime]$Now, [bool]$BusinessHours) {
    $sat = $Config.detection.saturation
    if ($sat -and $sat.enabled -eq $false) { return , @() }
    $mode = if ($sat -and $sat.mode) { [string]$sat.mode } else { 'log' }
    $thr = if ($sat -and $null -ne $sat.thresholdPercent) { [int]$sat.thresholdPercent } else { 80 }
    $needed = if ($sat -and $null -ne $sat.consecutiveChecks) { [int]$sat.consecutiveChecks } else { 3 }
    $bands = @(
        @{ Key = 'sat24'; Ev = 'saturacao24'; Label = '2,4 GHz'; Cu = 'CuTotal24'; Self = 'CuSelf24'; Ch = 'Channel24'; Top = 'Top24' },
        @{ Key = 'sat5'; Ev = 'saturacao5'; Label = '5 GHz'; Cu = 'CuTotal5'; Self = 'CuSelf5'; Ch = 'Channel5'; Top = 'Top5' }
    )
    $actions = @()
    foreach ($ap in $Aps) {
        $s = $State[$ap.Mac]
        if (-not $s) { $s = @{} }
        foreach ($b in $bands) {
            if ($null -eq $ap.($b.Cu)) { continue }
            $ss = $s[$b.Key]
            if (-not ($ss -is [hashtable])) { $ss = @{ count = 0; below = 0; active = $false; peak = 0 } }
            $cu = [int]$ap.($b.Cu)
            $where = "$($ap.Name) $($b.Label) canal $($ap.($b.Ch))"
            if (-not $BusinessHours) {
                if ($ss.active) {
                    $actions += @{ Kind = 'saturation'; Ap = $ap; Alert = ($mode -eq 'alert'); Text = "CANAL NORMALIZADO: $where - encerrado no fim do expediente; durou $(Format-Minutes ($Now - [datetime]$ss.since).TotalMinutes) (desde $(Format-When ([datetime]$ss.since) $Now)), pico $($ss.peak)%" }
                }
                $ss = @{ count = 0; below = 0; active = $false; peak = 0 }
            } elseif ($cu -ge $thr) {
                if ([int]$ss.count -eq 0) { $ss.first = $Now.ToString('o') }
                $ss.count = [int]$ss.count + 1
                $ss.below = 0
                if ($cu -gt [int]$ss.peak) { $ss.peak = $cu }
                if (-not $ss.active -and $ss.count -ge $needed) {
                    $ss.active = $true
                    $ss.since = $ss.first
                    $self = $ap.($b.Self)
                    $split = if ($null -ne $self) { " (deste AP $([Math]::Min($self, $cu))%, de fora $([Math]::Max(0, $cu - $self))%)" } else { '' }
                    $top = $ap.($b.Top)
                    $topTxt = if ($top -and $top.Rate -gt 0) { " Maior consumo: $($top.Name) $(Format-Rate $top.Rate)." } else { '' }
                    $same = @($Aps | Where-Object { $_.Mac -ne $ap.Mac -and $null -ne $_.($b.Cu) -and "$($_.($b.Ch))" -eq "$($ap.($b.Ch))" } | ForEach-Object { "$($_.Name) $($_.($b.Cu))%" })
                    $sameTxt = if ($same.Count -gt 0) { " No mesmo canal: $($same -join ', ')." } else { '' }
                    $actions += @{ Kind = 'saturation'; Ap = $ap; Alert = ($mode -eq 'alert'); Text = "CANAL SATURADO: $where - uso $cu%$split desde $(Format-When ([datetime]$ss.since) $Now).$topTxt$sameTxt" }
                    Add-WeeklyEvent $State $ap.Name $b.Ev $Now
                }
            } else {
                if ($ss.active) {
                    $ss.below = [int]$ss.below + 1
                    # Encerra depois de 2 checagens seguidas abaixo do limite, para nao abrir e
                    # fechar a ocorrencia a cada oscilacao.
                    if ($ss.below -ge 2) {
                        $actions += @{ Kind = 'saturation'; Ap = $ap; Alert = ($mode -eq 'alert'); Text = "CANAL NORMALIZADO: $where - durou $(Format-Minutes ($Now - [datetime]$ss.since).TotalMinutes) (desde $(Format-When ([datetime]$ss.since) $Now)), pico $($ss.peak)%" }
                        $ss = @{ count = 0; below = 0; active = $false; peak = 0 }
                    }
                } else {
                    $ss = @{ count = 0; below = 0; active = $false; peak = 0 }
                }
            }
            $s[$b.Key] = $ss
        }
        $State[$ap.Mac] = $s
    }
    return , $actions
}

# ---------------------------------------------------------------- quedas repetidas

# Eventos de clientes WiFi (conectou, desconectou, trocou de AP) do registro da controladora,
# entre $Since e $Until. Usa a API v2 (system-log), a mesma da tela "Registros" do UniFi.
function Get-UnifiClientEvents([datetime]$Since, [datetime]$Until, [int]$MaxPages = 10) {
    $site = $script:Unifi.Site
    $from = ([DateTimeOffset]$Since).ToUnixTimeMilliseconds()
    $to = ([DateTimeOffset]$Until).ToUnixTimeMilliseconds()
    $all = @()
    for ($p = 0; $p -lt $MaxPages; $p++) {
        $body = @{ timestampFrom = $from; timestampTo = $to; pageSize = 1000; categories = @('CLIENT_DEVICES'); pageNumber = $p }
        $page = @(Invoke-UnifiApi Post "/v2/api/site/$site/system-log/all" $body)
        $all += $page
        if ($page.Count -lt 1000) { break }
    }
    return , $all
}

# Conta, por AP, as quedas (desconexoes) e as trocas para outro AP em uma janela de tempo.
# Devolve @{ 'AP DEPOSITO' = @{ Drops; RoamsOut; Clients = @{ nome = quedas }; Signals = @() } }.
function Measure-DisconnectStats($Events, [datetime]$Since) {
    $from = ([DateTimeOffset]$Since).ToUnixTimeMilliseconds()
    $stats = @{}
    $get = {
        param([string]$Ap)
        if (-not $stats.ContainsKey($Ap)) { $stats[$Ap] = @{ Drops = 0; RoamsOut = 0; Clients = @{}; Signals = @() } }
        return $stats[$Ap]
    }
    foreach ($e in $Events) {
        if ($null -eq $e -or [int64]$e.timestamp -lt $from) { continue }
        $p = $e.parameters
        if (-not $p) { continue }
        if ($e.event -eq 'CLIENT_DISCONNECTED_WIRELESS') {
            $ap = [string]$p.DEVICE.name
            if (-not $ap) { continue }
            $s = & $get $ap
            $s.Drops++
            # O nome vem como "iPhone aa:01" (nome + fim do MAC), o que ja separa aparelhos iguais.
            $who = if ($p.CLIENT.name) { [string]$p.CLIENT.name } elseif ($p.CLIENT.id) { [string]$p.CLIENT.id } else { '?' }
            $s.Clients[$who] = [int]$s.Clients[$who] + 1
            $sig = 0
            if ($p.SIGNAL_STRENGTH -and [int]::TryParse([string]$p.SIGNAL_STRENGTH.name, [ref]$sig)) { $s.Signals += $sig }
        } elseif ($e.event -eq 'CLIENT_ROAMED') {
            $ap = [string]$p.DEVICE_FROM.name
            if (-not $ap) { continue }
            $s = & $get $ap
            $s.RoamsOut++
        }
    }
    # Quedas repetidas = quedas alem da primeira de cada aparelho. Assim, a saida para o almoco
    # ou o fim do expediente (muitos aparelhos caindo uma vez) nao conta; um AP derrubando os
    # mesmos aparelhos varias vezes, sim.
    foreach ($s in $stats.Values) { $s.Repeated = [int]$s.Drops - $s.Clients.Count }
    return $stats
}

# AP derrubando conexoes: disconnects.threshold quedas repetidas ou mais (as mesmas pessoas
# caindo de novo) na ultima disconnects.windowMinutes (padrao 20 em 60 min), no expediente.
# E o "meio travado": o radio transmite e tem clientes, mas derruba aparelhos com sinal bom
# e os empurra para outros APs.
# Alerta, lembrete a cada reminderMinutes e aviso quando normalizar (2 checagens abaixo da metade
# do limite). Fora do expediente encerra sem aviso. $Stats vem de Measure-DisconnectStats;
# se for $null (falha ao ler o registro), nada muda.
function Get-DisconnectActions($Config, [hashtable]$State, $Stats, $Aps, [datetime]$Now, [bool]$BusinessHours) {
    $dc = $Config.detection.disconnects
    if ($null -eq $Stats -or ($dc -and $dc.enabled -eq $false)) { return , @() }
    $mode = if ($dc -and $dc.mode) { [string]$dc.mode } else { 'alert' }
    $thr = if ($dc -and $null -ne $dc.threshold) { [int]$dc.threshold } else { 20 }
    $win = if ($dc -and $null -ne $dc.windowMinutes) { [int]$dc.windowMinutes } else { 60 }
    $reminder = [int]$Config.detection.reminderMinutes
    $actions = @()
    foreach ($ap in $Aps) {
        $s = $State[$ap.Mac]
        if (-not $s) { $s = @{} }
        $q = $s['quedas']
        if (-not ($q -is [hashtable])) { $q = @{ active = $false; below = 0; peak = 0 } }
        $st = $Stats[$ap.Name]
        $n = if ($st) { [int]$st.Repeated } else { 0 }
        if (-not $BusinessHours) {
            if ($q.active) { $actions += @{ Kind = 'log'; Text = "QUEDAS: $($ap.Name) - ocorrencia encerrada no fim do expediente (pico $($q.peak) em $win min)" } }
            $q = @{ active = $false; below = 0; peak = 0 }
        } elseif ($n -ge $thr) {
            $q.below = 0
            if ($n -gt [int]$q.peak) { $q.peak = $n }
            $last = if ($q.lastAlert) { [datetime]$q.lastAlert } else { $null }
            $due = (-not $q.active) -or ($last -and ($Now - $last).TotalMinutes -ge ($reminder - 2))
            if ($due) {
                $prefix = if ($q.active) { 'Continua' } else { 'Alerta' }
                if (-not $q.active) { $q.since = $Now.ToString('o'); Add-WeeklyEvent $State $ap.Name 'quedas' $Now }
                $top = @($st.Clients.GetEnumerator() | Sort-Object @{ e = 'Value'; Descending = $true }, Name | Select-Object -First 3 | ForEach-Object { "$($_.Name) ($($_.Value)x)" })
                $sigTxt = ''
                if ($st.Signals.Count -gt 0) {
                    $sorted = @($st.Signals | Sort-Object)
                    $sigTxt = " com sinal mediano de $($sorted[[int][Math]::Floor($sorted.Count / 2)]) dBm"
                }
                $text = "**$prefix - quedas repetidas - $($ap.Name)**: $([int]$st.Drops) desconexoes de $($st.Clients.Count) aparelhos nos ultimos $win min$sigTxt (os mesmos aparelhos caindo de novo), alem de $([int]$st.RoamsOut) trocas para outros APs.`n`n" +
                    "- Mais afetados: $($top -join ', ')`n" +
                    "- O AP pode estar meio travado: transmite, mas derruba os aparelhos. Reiniciar costuma resolver.`n`n" +
                    "Para reiniciar, escreva: /reiniciar $($ap.Name)"
                $actions += @{ Kind = 'disconnects'; Ap = $ap; Alert = ($mode -eq 'alert'); Text = $text }
                $q.active = $true
                $q.lastAlert = $Now.ToString('o')
            }
        } elseif ($q.active) {
            if ($n -lt [Math]::Ceiling($thr / 2)) { $q.below = [int]$q.below + 1 } else { $q.below = 0 }
            if ($q.below -ge 2) {
                $drops = if ($st) { [int]$st.Drops } else { 0 }
                $actions += @{ Kind = 'disconnects'; Ap = $ap; Alert = ($mode -eq 'alert'); Text = "**Quedas normalizadas - $($ap.Name)**: $drops desconexoes nos ultimos $win min. Ocorrencia desde $(Format-When ([datetime]$q.since) $Now), pico de $($q.peak) quedas repetidas." }
                $q = @{ active = $false; below = 0; peak = 0 }
            }
        }
        $s['quedas'] = $q
        $State[$ap.Mac] = $s
    }
    return , $actions
}

# ---------------------------------------------------------------- resumo semanal

function Get-WeekState([hashtable]$State, [datetime]$Now) {
    $w = $State['_semana']
    if (-not ($w -is [hashtable])) {
        $w = @{ start = $Now.ToString('o'); n = 0; c24 = 0; ctot = 0; aps = @{}; events = @{} }
        $State['_semana'] = $w
    }
    foreach ($k in 'aps', 'events') { if (-not ($w[$k] -is [hashtable])) { $w[$k] = @{} } }
    return $w
}

# Conta um evento da semana (travamento, reinicioChat, reinicioFora, foraDoAr, quedas, saturacao24, saturacao5).
function Add-WeeklyEvent([hashtable]$State, [string]$Ap, [string]$Kind, [datetime]$Now) {
    $w = Get-WeekState $State $Now
    if (-not ($w.events[$Ap] -is [hashtable])) { $w.events[$Ap] = @{} }
    $w.events[$Ap][$Kind] = [int]$w.events[$Ap][$Kind] + 1
}

# Acumula, no expediente, o uso dos canais por AP e a parcela de aparelhos em 2,4 GHz.
function Update-WeeklyStats([hashtable]$State, $Aps, [datetime]$Now, [bool]$BusinessHours) {
    $w = Get-WeekState $State $Now
    if (-not $BusinessHours) { return }
    $w.n = [int]$w.n + 1
    foreach ($ap in $Aps) {
        $a = $w.aps[$ap.Name]
        if (-not ($a -is [hashtable])) { $a = @{ cu24s = 0; cu24n = 0; cu5s = 0; cu5n = 0 } }
        if ($null -ne $ap.CuTotal24) { $a.cu24s = [double]$a.cu24s + $ap.CuTotal24; $a.cu24n = [int]$a.cu24n + 1 }
        if ($null -ne $ap.CuTotal5) { $a.cu5s = [double]$a.cu5s + $ap.CuTotal5; $a.cu5n = [int]$a.cu5n + 1 }
        $w.aps[$ap.Name] = $a
        $w.c24 = [double]$w.c24 + $ap.Clients24
        $w.ctot = [double]$w.ctot + $ap.Clients24 + $ap.Clients5
    }
}

function Format-WeeklySummary([hashtable]$W, $Aps, [string]$Title, [datetime]$From, [datetime]$To) {
    $ev = if ($W.events -is [hashtable]) { $W.events } else { @{} }
    $list = {
        param([string[]]$Kinds, [string]$Suffix)
        $items = @()
        foreach ($ap in $ev.Keys) {
            $n = 0; foreach ($k in $Kinds) { $n += [int]$ev[$ap][$k] }
            if ($n -gt 0) { $items += [pscustomobject]@{ Ap = $ap; N = $n } }
        }
        if ($items.Count -eq 0) { return 'nenhum' }
        return (($items | Sort-Object @{ e = 'N'; Descending = $true }, Ap | ForEach-Object { "$($_.Ap) $($_.N)x" }) -join ', ')
    }
    $sat = @()
    foreach ($ap in ($ev.Keys | Sort-Object)) {
        if ([int]$ev[$ap]['saturacao24'] -gt 0) { $sat += "$ap 2,4 GHz $([int]$ev[$ap]['saturacao24'])x" }
        if ([int]$ev[$ap]['saturacao5'] -gt 0) { $sat += "$ap 5 GHz $([int]$ev[$ap]['saturacao5'])x" }
    }
    $lines = @(
        "- **Travamentos (alertas):** $(& $list @('travamento'))",
        "- **Reinicios pelo Chat:** $(& $list @('reinicioChat'))",
        "- **Reinicios fora do Chat** (controladora, energia ou sozinho): $(& $list @('reinicioFora'))",
        "- **APs fora do ar:** $(& $list @('foraDoAr'))",
        "- **Quedas repetidas** (AP derrubando conexoes): $(& $list @('quedas'))",
        "- **Canal saturado:** $(if ($sat.Count) { $sat -join ', ' } else { 'nenhum' })"
    )
    # Atencao: o PowerShell nao diferencia maiusculas, entao nao reutilize o nome $Aps aqui.
    $apStats = if ($W.aps -is [hashtable]) { $W.aps } else { @{} }
    if ([int]$W.n -gt 0 -and $apStats.Count -gt 0) {
        $s24 = 0.0; $n24 = 0; $s5 = 0.0; $n5 = 0; $avg = @()
        foreach ($name in $apStats.Keys) {
            $a = $apStats[$name]
            if ([int]$a.cu24n -gt 0) { $s24 += [double]$a.cu24s; $n24 += [int]$a.cu24n; $avg += [pscustomobject]@{ T = "$name 2,4 GHz"; V = [double]$a.cu24s / [int]$a.cu24n } }
            if ([int]$a.cu5n -gt 0) { $s5 += [double]$a.cu5s; $n5 += [int]$a.cu5n; $avg += [pscustomobject]@{ T = "$name 5 GHz"; V = [double]$a.cu5s / [int]$a.cu5n } }
        }
        $m24 = if ($n24) { [Math]::Round($s24 / $n24) } else { 0 }
        $m5 = if ($n5) { [Math]::Round($s5 / $n5) } else { 0 }
        $topUse = ($avg | Sort-Object V -Descending | Select-Object -First 3 | ForEach-Object { "$($_.T) $([Math]::Round($_.V))%" }) -join ', '
        $lines += "- **Uso medio dos canais no expediente:** 2,4 GHz $m24% e 5 GHz $m5%. Mais altos: $topUse"
        $pct = if ([double]$W.ctot -gt 0) { [Math]::Round(100 * [double]$W.c24 / [double]$W.ctot) } else { 0 }
        $lines += "- **Aparelhos em 2,4 GHz:** $pct% em media no expediente"
    } else {
        $lines += '- **Uso dos canais:** ainda sem checagens no expediente neste periodo'
    }
    $fw = @($Aps | Where-Object { $_.Version } | Group-Object Version | Sort-Object Count -Descending | ForEach-Object { "$($_.Name) em $($_.Count) APs" })
    if ($fw.Count -gt 0) { $lines += "- **Firmware:** $($fw -join '; ')" }
    return "**$Title ($($From.ToString('dd/MM')) a $($To.ToString('dd/MM')))**`n`n" + ($lines -join "`n")
}

# Envia o resumo na primeira checagem depois de summary.dayOfWeek as summary.hour (padrao:
# segunda as 8h) e comeca a contar a semana seguinte.
function Get-WeeklySummaryAction($Config, [hashtable]$State, $Aps, [datetime]$Now) {
    $sc = $Config.summary
    if ($sc -and $sc.enabled -eq $false) { return $null }
    $day = if ($sc -and $null -ne $sc.dayOfWeek) { [int]$sc.dayOfWeek } else { 1 }
    $hour = if ($sc -and $null -ne $sc.hour) { [int]$sc.hour } else { 8 }
    $w = Get-WeekState $State $Now
    $trigger = $Now.Date.AddHours($hour).AddDays(-((([int]$Now.DayOfWeek) - $day + 7) % 7))
    if ($trigger -gt $Now) { $trigger = $trigger.AddDays(-7) }
    $start = [datetime]$w.start
    if ($start -ge $trigger) { return $null }
    if ($w.lastSummary -and ([datetime]$w.lastSummary) -ge $trigger) { return $null }
    $text = Format-WeeklySummary $w $Aps 'Resumo semanal do WiFi' $start $Now
    $State['_semana'] = @{ start = $Now.ToString('o'); lastSummary = $Now.ToString('o'); n = 0; c24 = 0; ctot = 0; aps = @{}; events = @{} }
    return @{ Kind = 'summary'; Text = $text }
}

# ---------------------------------------------------------------- vigia (monitor e ouvinte parados)

function Test-StaleBeat([string]$Last, [datetime]$Now, [double]$MaxMinutes) {
    if (-not $Last) { return $false }
    return (($Now - [datetime]$Last).TotalMinutes -gt $MaxMinutes)
}

# Atraso maximo aceito para a checagem: watchdog.checkerMaxMinutes no expediente; fora dele, o
# intervalo das checagens (offHoursIntervalMinutes) mais a mesma folga.
function Get-CheckerMaxGap($Config, [datetime]$LastRun, [datetime]$Now) {
    $wd = $Config.watchdog
    $max = if ($wd -and $null -ne $wd.checkerMaxMinutes) { [int]$wd.checkerMaxMinutes } else { 15 }
    if ((Test-BusinessHours $Config $Now) -and (Test-BusinessHours $Config $LastRun)) { return $max }
    return ([int]$Config.detection.offHoursIntervalMinutes + $max)
}

# Avisa uma vez quando algo para e uma vez quando volta. Devolve o texto a enviar ou $null.
function Update-Watchdog([hashtable]$Flags, [string]$Key, [bool]$Stale, [string]$DownText, [string]$UpText) {
    if ($Stale -and -not $Flags[$Key]) { $Flags[$Key] = $true; return $DownText }
    if (-not $Stale -and $Flags[$Key]) { $Flags[$Key] = $false; return $UpText }
    return $null
}

function Restart-UnifiAp([string]$Mac) {
    $site = $script:Unifi.Site
    $null = Invoke-UnifiApi Post "/api/s/$site/cmd/devmgr" @{ cmd = 'restart'; mac = $Mac.ToLowerInvariant() }
}

# ---------------------------------------------------------------- Google: token OAuth da conta de servico

function ConvertTo-Base64Url([byte[]]$Bytes) {
    return [Convert]::ToBase64String($Bytes).TrimEnd('=').Replace('+', '-').Replace('/', '_')
}

function New-ServiceAccountJwt($ServiceAccount, [string]$Scope, [datetime]$Now = [DateTime]::UtcNow) {
    $iat = [int][Math]::Floor(($Now - [DateTime]'1970-01-01').TotalSeconds)
    $header = @{ alg = 'RS256'; typ = 'JWT' } | ConvertTo-Json -Compress
    $claims = @{ iss = $ServiceAccount.client_email; scope = $Scope; aud = $ServiceAccount.token_uri; iat = $iat; exp = $iat + 3600 } | ConvertTo-Json -Compress
    $unsigned = (ConvertTo-Base64Url ([Text.Encoding]::UTF8.GetBytes($header))) + '.' + (ConvertTo-Base64Url ([Text.Encoding]::UTF8.GetBytes($claims)))
    $pem = ($ServiceAccount.private_key -replace '-----[A-Z ]+-----', '') -replace '\s', ''
    $key = [Security.Cryptography.CngKey]::Import([Convert]::FromBase64String($pem), [Security.Cryptography.CngKeyBlobFormat]::Pkcs8PrivateBlob)
    $rsa = New-Object Security.Cryptography.RSACng($key)
    try {
        $sig = $rsa.SignData([Text.Encoding]::UTF8.GetBytes($unsigned), [Security.Cryptography.HashAlgorithmName]::SHA256, [Security.Cryptography.RSASignaturePadding]::Pkcs1)
    } finally { $rsa.Dispose(); $key.Dispose() }
    return $unsigned + '.' + (ConvertTo-Base64Url $sig)
}

function Get-GoogleToken($Config) {
    if ($script:GoogleToken -and $script:GoogleTokenExp -gt (Get-Date).AddMinutes(2)) { return $script:GoogleToken }
    $sa = [IO.File]::ReadAllText((Resolve-AppPath $Config.google.serviceAccountKeyFile), [Text.Encoding]::UTF8) | ConvertFrom-Json
    $scope = 'https://www.googleapis.com/auth/chat.bot https://www.googleapis.com/auth/pubsub'
    $jwt = New-ServiceAccountJwt $sa $scope
    $resp = Invoke-RestMethod -Method Post -Uri $sa.token_uri -UseBasicParsing -Body @{
        grant_type = 'urn:ietf:params:oauth:grant-type:jwt-bearer'; assertion = $jwt }
    $script:GoogleToken = $resp.access_token
    $script:GoogleTokenExp = (Get-Date).AddSeconds([int]$resp.expires_in)
    return $script:GoogleToken
}

function Send-ChatMessage($Config, [string]$Space, [string]$Text, [string]$Thread = $null, $Cards = $null) {
    if ([string]::IsNullOrWhiteSpace($Space)) { throw 'Espaco do Google Chat nao definido (google.alertSpace).' }
    $token = Get-GoogleToken $Config
    $body = @{ text = $Text }
    if ($Cards) { $body.cardsV2 = @($Cards) }   # a API exige uma lista, mesmo com um cartao so
    $uri = "https://chat.googleapis.com/v1/$Space/messages"
    if ($Thread) {
        $body.thread = @{ name = $Thread }
        $uri += '?messageReplyOption=REPLY_MESSAGE_FALLBACK_TO_NEW_THREAD'
    }
    $null = Invoke-JsonRequest -Method Post -Uri $uri -Body $body -Headers @{ Authorization = "Bearer $token" }
}

# Troca o texto de uma mensagem enviada pelo app e remove os botoes dela
# (usado depois de um clique em "Reiniciar agora" ou "Cancelar").
function Update-ChatMessage($Config, [string]$MessageName, [string]$Text) {
    $token = Get-GoogleToken $Config
    $body = @{ text = $Text; cardsV2 = @() }
    $null = Invoke-JsonRequest -Method Patch -Uri "https://chat.googleapis.com/v1/${MessageName}?updateMask=text,cardsV2" -Body $body -Headers @{ Authorization = "Bearer $token" }
}

# Cartao com os botoes de confirmacao de reinicio. O clique chega ao ouvinte como evento
# CARD_CLICKED (pelo mesmo Pub/Sub), com o nome da funcao e o codigo do pedido.
function New-RestartCard([string]$Code) {
    $param = @(@{ key = 'code'; value = $Code })
    # A virgula impede o PowerShell de desfazer a lista de um item ao devolver da funcao.
    return , @(@{
        cardId = "reinicio-$Code"
        card   = @{ sections = @(@{ widgets = @(@{ buttonList = @{ buttons = @(
            @{ text = 'Reiniciar agora'; color = @{ red = 0.85; green = 0.2; blue = 0.2; alpha = 1 }; onClick = @{ action = @{ function = 'confirmRestart'; parameters = $param } } },
            @{ text = 'Cancelar'; onClick = @{ action = @{ function = 'cancelRestart'; parameters = $param } } }
        ) } }) }) }
    })
}

# ---------------------------------------------------------------- Google: Pub/Sub (eventos do app do Chat)

function Receive-PubSubMessages($Config, [int]$Max = 10) {
    $token = Get-GoogleToken $Config
    $sub = "projects/$($Config.google.projectId)/subscriptions/$($Config.google.subscription)"
    $resp = Invoke-JsonRequest -Method Post -Uri "https://pubsub.googleapis.com/v1/${sub}:pull" -Body @{ maxMessages = $Max } -Headers @{ Authorization = "Bearer $token" } -TimeoutSec 90
    return @($resp.receivedMessages | Where-Object { $_ })
}

function Confirm-PubSubMessages($Config, [string[]]$AckIds) {
    if (-not $AckIds -or $AckIds.Count -eq 0) { return }
    $token = Get-GoogleToken $Config
    $sub = "projects/$($Config.google.projectId)/subscriptions/$($Config.google.subscription)"
    $null = Invoke-JsonRequest -Method Post -Uri "https://pubsub.googleapis.com/v1/${sub}:acknowledge" -Body @{ ackIds = $AckIds } -Headers @{ Authorization = "Bearer $token" }
}

# Comandos de barra cadastrados no app (Google Chat API -> Configuracao -> Comandos).
# O Chat envia so o ID do comando; o nome aqui vira o comando de texto equivalente.
$script:SlashCommands = @{ 1 = 'status'; 2 = 'reiniciar'; 3 = 'confirmar'; 4 = 'resumo'; 5 = 'saturacao'; 6 = 'ajuda' }

# Texto do comando a partir do ID do comando de barra e dos argumentos digitados depois dele.
function Resolve-SlashCommand($CommandId, [string]$Arguments, [string]$Text) {
    $id = 0
    if ([int]::TryParse([string]$CommandId, [ref]$id) -and $script:SlashCommands.ContainsKey($id)) {
        return ($script:SlashCommands[$id] + ' ' + ([string]$Arguments).Trim()).Trim()
    }
    # ID desconhecido: usa o texto digitado sem a barra (ex.: "/status" -> "status").
    return (([string]$Text).Trim() -replace '^/', '')
}

# Normaliza o evento do Chat (formato classico ou de complemento do Workspace).
function Get-ChatEventInfo($Event) {
    $info = @{ Type = $null; User = $null; UserId = $null; Space = $null; Thread = $null; Text = ''; Action = $null; Params = @{}; MessageName = $null }
    if ($Event.chat) {
        $c = $Event.chat
        $info.User = $c.user.email
        $info.UserId = $c.user.name
        if ($c.messagePayload) {
            $m = $c.messagePayload.message
            $info.Type = 'MESSAGE'; $info.Space = $c.messagePayload.space.name
            $info.Thread = $m.thread.name
            $info.Text = if ($m.argumentText) { $m.argumentText } else { $m.text }
        } elseif ($c.appCommandPayload) {
            $p = $c.appCommandPayload
            $info.Type = 'MESSAGE'; $info.Space = $p.space.name
            $info.Thread = $p.message.thread.name
            $info.Text = Resolve-SlashCommand $p.appCommandMetadata.appCommandId $p.message.argumentText $p.message.text
        } elseif ($c.addedToSpacePayload) {
            $info.Type = 'ADDED_TO_SPACE'; $info.Space = $c.addedToSpacePayload.space.name
        }
    } else {
        $info.Type = $Event.type
        $info.User = $Event.user.email
        $info.UserId = $Event.user.name
        $info.Space = $Event.space.name
        if ($Event.message) {
            $info.MessageName = $Event.message.name
            $info.Thread = $Event.message.thread.name
            $info.Text = if ($Event.message.argumentText) { $Event.message.argumentText } else { $Event.message.text }
            if ($Event.message.slashCommand) {
                $info.Text = Resolve-SlashCommand $Event.message.slashCommand.commandId $Event.message.argumentText $Event.message.text
            }
        }
        if ($Event.type -eq 'APP_COMMAND') {
            # Formato mais novo de comando do app: tratado como mensagem comum.
            $info.Type = 'MESSAGE'
            $id = if ($Event.appCommandMetadata) { $Event.appCommandMetadata.appCommandId } else { $null }
            $info.Text = Resolve-SlashCommand $id $Event.message.argumentText $Event.message.text
        }
        if ($Event.type -eq 'CARD_CLICKED') {
            # Clique em botao: o texto da mensagem e o do cartao, nao um comando.
            $info.Text = ''
            $info.Action = if ($Event.common.invokedFunction) { $Event.common.invokedFunction } else { $Event.action.actionMethodName }
            if ($Event.common.parameters) {
                foreach ($p in $Event.common.parameters.PSObject.Properties) { $info.Params[$p.Name] = [string]$p.Value }
            } elseif ($Event.action.parameters) {
                foreach ($p in $Event.action.parameters) { $info.Params[$p.key] = [string]$p.value }
            }
        }
    }
    if ($null -eq $info.Text) { $info.Text = '' }
    $info.Text = $info.Text.Trim()
    return $info
}

function Format-ApLine($Ap) {
    $flag = if ($Ap.Suspect) { ' - **5 GHz sem clientes**' } else { '' }
    return ("{0}: 2,4 GHz {1} | 5 GHz {2} (canal {3}){4}" -f $Ap.Name, $Ap.Clients24, $Ap.Clients5, $Ap.Channel5, $flag)
}

# O Google Chat usa Markdown: uma quebra de linha simples vira espaco. Cada AP vira um item
# de lista (uma linha por AP) e o titulo fica separado por uma linha em branco.
function Format-ApList([string]$Title, $Aps) {
    $items = @($Aps | Sort-Object Name | ForEach-Object { '- ' + (Format-ApLine $_) })
    return ($Title + "`n`n" + ($items -join "`n"))
}
