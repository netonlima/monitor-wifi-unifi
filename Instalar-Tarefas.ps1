<#
.SYNOPSIS
    Registra as duas tarefas agendadas do monitor de WiFi. Rode como Administrador.
.DESCRIPTION
    - "MonitorWifi - Checagem 5 GHz": roda Checar-Radios5G.ps1 a cada 5 minutos.
    - "MonitorWifi - Comandos Chat": roda Ouvir-ComandosChat.ps1 continuamente, iniciando com o Windows.
    As duas rodam com a conta informada, que deve ser a mesma usada no Configurar.ps1.
#>
$ErrorActionPreference = 'Stop'

$principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'Rode este script em um PowerShell aberto como Administrador.'
}

$dir = $PSScriptRoot
$ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$cred = Get-Credential -Message 'Conta do Windows que vai executar as tarefas (a mesma usada no Configurar.ps1)'
$user = $cred.UserName
$pass = $cred.GetNetworkCredential().Password

# Checagem a cada 5 minutos
$act1 = New-ScheduledTaskAction -Execute $ps -Argument "-NoProfile -ExecutionPolicy RemoteSigned -File `"$dir\Checar-Radios5G.ps1`"" -WorkingDirectory $dir
$trg1 = New-ScheduledTaskTrigger -Once -At (Get-Date).Date -RepetitionInterval (New-TimeSpan -Minutes 5) -RepetitionDuration (New-TimeSpan -Days 3650)
$set1 = New-ScheduledTaskSettingsSet -ExecutionTimeLimit (New-TimeSpan -Minutes 4) -MultipleInstances IgnoreNew -StartWhenAvailable
Register-ScheduledTask -TaskName 'MonitorWifi - Checagem 5 GHz' -Action $act1 -Trigger $trg1 -Settings $set1 -User $user -Password $pass -RunLevel Limited -Force | Out-Null

# Ouvinte de comandos, sempre ligado
$act2 = New-ScheduledTaskAction -Execute $ps -Argument "-NoProfile -ExecutionPolicy RemoteSigned -File `"$dir\Ouvir-ComandosChat.ps1`"" -WorkingDirectory $dir
$trg2 = New-ScheduledTaskTrigger -AtStartup
$set2 = New-ScheduledTaskSettingsSet -ExecutionTimeLimit ([TimeSpan]::Zero) -RestartCount 999 -RestartInterval (New-TimeSpan -Minutes 1) -MultipleInstances IgnoreNew -StartWhenAvailable
Register-ScheduledTask -TaskName 'MonitorWifi - Comandos Chat' -Action $act2 -Trigger $trg2 -Settings $set2 -User $user -Password $pass -RunLevel Limited -Force | Out-Null
Start-ScheduledTask -TaskName 'MonitorWifi - Comandos Chat'

Write-Host 'Tarefas registradas e ouvinte iniciado.' -ForegroundColor Green
Write-Host "Logs em: $dir\logs"
