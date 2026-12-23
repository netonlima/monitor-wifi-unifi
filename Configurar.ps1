<#
.SYNOPSIS
    Configuracao inicial: guarda a senha da controladora, fixa o certificado dela e testa tudo.
.DESCRIPTION
    Rode este script COM A MESMA CONTA DO WINDOWS que vai executar as tarefas agendadas
    (a senha e protegida pelo Windows e so essa conta consegue le-la).
#>
. "$PSScriptRoot\common.ps1"

$cfgFile = Resolve-AppPath 'config.json'
if (-not (Test-Path $cfgFile)) {
    Copy-Item (Resolve-AppPath 'config.example.json') $cfgFile
    Write-Host "Criei o config.json a partir do exemplo. Edite os campos do Google e allowedUsers e rode este script de novo." -ForegroundColor Yellow
    exit 1
}
$cfg = Get-AppConfig

# 1. Pasta de segredos acessivel so para esta conta, Administradores e SYSTEM
$secrets = Resolve-AppPath 'segredos'
if (-not (Test-Path $secrets)) { New-Item -ItemType Directory -Path $secrets | Out-Null }
$me = [Security.Principal.WindowsIdentity]::GetCurrent().Name
& icacls $secrets /inheritance:r /grant:r "${me}:(OI)(CI)F" '*S-1-5-32-544:(OI)(CI)F' '*S-1-5-18:(OI)(CI)F' | Out-Null
Write-Host "Pasta de segredos protegida: $secrets"

# 2. Credencial da controladora (protegida por DPAPI para a conta atual)
$credFile = Resolve-AppPath $cfg.unifi.credentialFile
if ((Test-Path $credFile) -and (Read-Host 'Ja existe uma credencial salva. Substituir? (s/n)') -ne 's') {
    Write-Host 'Mantendo a credencial atual.'
} else {
    $cred = Get-Credential -Message 'Usuario e senha do administrador local da controladora UniFi usado pelo monitor'
    $cred | Export-Clixml $credFile
    Write-Host 'Credencial salva.'
}

# 3. Certificado da controladora
$uri = [Uri]$cfg.unifi.baseUrl
$sha = Get-RemoteCertSha256 $uri.Host $uri.Port
Write-Host ''
Write-Host "Certificado apresentado por $($uri.Host):$($uri.Port)"
Write-Host "SHA-256: $sha" -ForegroundColor Cyan
Write-Host 'Confira esse valor no certificado da controladora (no navegador: cadeado > certificado > impressao digital SHA-256).'
if ((Read-Host 'O valor confere? (s/n)') -ne 's') { Write-Host 'Cancelado.'; exit 1 }
$raw = [IO.File]::ReadAllText($cfgFile, [Text.Encoding]::UTF8) | ConvertFrom-Json
$raw.unifi.certSha256 = $sha
[IO.File]::WriteAllText($cfgFile, ($raw | ConvertTo-Json -Depth 10), [Text.Encoding]::UTF8)
$cfg = Get-AppConfig

# 4. Teste da controladora
Write-Host ''
Write-Host 'Testando acesso a controladora...'
Connect-Unifi $cfg
try { $aps = @(Get-ApSnapshot $cfg) } finally { Disconnect-Unifi }
Write-Host "OK: $($aps.Count) APs lidos." -ForegroundColor Green
$aps | Sort-Object Name | ForEach-Object { Write-Host ('  ' + (Format-ApLine $_)) }

# 5. Teste do Google
Write-Host ''
Write-Host 'Testando acesso ao Google (token da conta de servico)...'
$null = Get-GoogleToken $cfg
Write-Host 'OK: token obtido.' -ForegroundColor Green
if ($cfg.google.alertSpace) {
    Send-ChatMessage $cfg $cfg.google.alertSpace 'Monitor de WiFi configurado. Este espaco recebera os alertas.'
    Write-Host "OK: mensagem de teste enviada para $($cfg.google.alertSpace)." -ForegroundColor Green
} else {
    Write-Host 'google.alertSpace ainda vazio: adicione o app a um espaco do Chat; ele respondera com o identificador do espaco.' -ForegroundColor Yellow
}
