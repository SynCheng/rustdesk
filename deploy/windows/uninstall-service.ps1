<#
.SYNOPSIS
    卸载由 install-service.ps1 安装的 RustDesk 系统服务与防火墙规则。
#>

param(
    [string]$InstallDir = "$env:ProgramFiles\RustDesk",
    [switch]$RemoveFiles
)

$ErrorActionPreference = "Stop"

$isAdmin = ([Security.Principal.WindowsPrincipal] [Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
    $argList = @("-NoProfile", "-ExecutionPolicy", "Bypass", "-File", "`"$PSCommandPath`"")
    if ($InstallDir) { $argList += @("-InstallDir", "`"$InstallDir`"") }
    if ($RemoveFiles) { $argList += "-RemoveFiles" }
    Start-Process powershell.exe -Verb RunAs -ArgumentList $argList
    exit 0
}

$TargetExe = Join-Path $InstallDir "rustdesk.exe"
if (Test-Path $TargetExe) {
    & $TargetExe --uninstall-service
    Start-Sleep -Seconds 2
}

$svc = Get-Service -Name "RustDesk" -ErrorAction SilentlyContinue
if ($svc) {
    Stop-Service -Name "RustDesk" -Force -ErrorAction SilentlyContinue
    sc.exe delete RustDesk | Out-Null
}

Get-Process -Name "rustdesk" -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
Get-NetFirewallRule -DisplayName "RustDesk-Personal*" -ErrorAction SilentlyContinue | Remove-NetFirewallRule -ErrorAction SilentlyContinue

if ($RemoveFiles -and (Test-Path $InstallDir)) {
    Remove-Item -Path $InstallDir -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Host "RustDesk 系统服务与防火墙规则已清理完成。" -ForegroundColor Green
