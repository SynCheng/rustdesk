<#
.SYNOPSIS
    一键将本地编译的 RustDesk 安装为 Windows 系统服务（解决 VMware 虚拟机无法操控、UAC 锁屏可连、保持 GPU 零拷贝与 P2P 防火墙放行）。
.DESCRIPTION
    请右键“使用 PowerShell 运行”，或在管理员 PowerShell 中直接执行：
      powershell -ExecutionPolicy Bypass -File .\deploy\windows\install-service.ps1
#>

param(
    [string]$SourceDir = "",
    [string]$InstallDir = "$env:ProgramFiles\RustDesk",
    [switch]$SkipPowerPolicy
)

$ErrorActionPreference = "Stop"
$LogFile = Join-Path $env:TEMP "rustdesk-install-service.log"

# 自动请求管理员权限
$isAdmin = ([Security.Principal.WindowsPrincipal] [Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
    Write-Host "[提示] 正在请求管理员权限以安装系统服务并配置防火墙，请在弹出的 UAC 窗口点击「是」..." -ForegroundColor Yellow
    $argList = @("-NoProfile", "-ExecutionPolicy", "Bypass", "-File", "`"$PSCommandPath`"")
    if ($SourceDir) { $argList += @("-SourceDir", "`"$SourceDir`"") }
    if ($InstallDir) { $argList += @("-InstallDir", "`"$InstallDir`"") }
    if ($SkipPowerPolicy) { $argList += "-SkipPowerPolicy" }
    $proc = Start-Process powershell.exe -Verb RunAs -ArgumentList $argList -Wait -PassThru
    if (Test-Path $LogFile) {
        Get-Content $LogFile
    }
    exit $proc.ExitCode
}

Start-Transcript -Path $LogFile -Force | Out-Null
try {

$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot "..\..")).Path
if (-not $SourceDir) {
    $SourceDir = Join-Path $RepoRoot "flutter\build\windows\x64\runner\Release"
}

$SourceExe = Join-Path $SourceDir "rustdesk.exe"
if (-not (Test-Path $SourceExe)) {
    Write-Error "未找到编译产物：$SourceExe`n请先完成 Windows 编译，或通过 -SourceDir 指定包含 rustdesk.exe 的目录。"
    exit 1
}

Write-Host "=== 1/4 停止旧进程与旧服务 ===" -ForegroundColor Cyan
$svc = Get-Service -Name "RustDesk" -ErrorAction SilentlyContinue
if ($svc) {
    if ($svc.Status -ne "Stopped") {
        Stop-Service -Name "RustDesk" -Force -ErrorAction SilentlyContinue
        Start-Sleep -Seconds 2
    }
}
Get-Process -Name "rustdesk" -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
Start-Sleep -Milliseconds 800

Write-Host "=== 2/4 同步程序文件到 $InstallDir ===" -ForegroundColor Cyan
New-Item -ItemType Directory -Force -Path $InstallDir | Out-Null
Copy-Item -Path (Join-Path $SourceDir "*") -Destination $InstallDir -Recurse -Force

$TargetExe = Join-Path $InstallDir "rustdesk.exe"
if (-not (Test-Path $TargetExe)) {
    Write-Error "复制失败，目标文件不存在：$TargetExe"
    exit 1
}

Write-Host "=== 3/4 安装并启动 RustDesk 系统服务（LocalSystem） ===" -ForegroundColor Cyan
# 使用系统服务运行可彻底解除 Windows UIPI 对 VMware Workstation / Hyper-V / 管理员窗口的拦截，
# 且不会触发 Portable 提权模式下禁用 GPU VRAM 零拷贝的问题。
& $TargetExe --install-service
Start-Sleep -Seconds 2

$svc = Get-Service -Name "RustDesk" -ErrorAction SilentlyContinue
if ($null -eq $svc) {
    Write-Warning "未检测到名为 RustDesk 的系统服务，尝试使用 sc.exe 注册服务..."
    sc.exe create RustDesk binPath= "`"$TargetExe`" --service" start= auto DisplayName= "RustDesk Service" | Out-Null
    sc.exe start RustDesk | Out-Null
    Start-Sleep -Seconds 2
    $svc = Get-Service -Name "RustDesk" -ErrorAction SilentlyContinue
} elseif ($svc.Status -ne "Running") {
    Start-Service -Name "RustDesk"
    Start-Sleep -Seconds 2
    $svc = Get-Service -Name "RustDesk" -ErrorAction SilentlyContinue
}

Write-Host "=== 4/4 配置 Windows 防火墙放行（P2P 直连 & IPv6 & 局域网发现） ===" -ForegroundColor Cyan
$rulePrefix = "RustDesk-Personal"
Get-NetFirewallRule -DisplayName "$rulePrefix*" -ErrorAction SilentlyContinue | Remove-NetFirewallRule -ErrorAction SilentlyContinue

New-NetFirewallRule -DisplayName "$rulePrefix-App-In" -Direction Inbound -Program $TargetExe -Action Allow -Profile Any -Protocol Any | Out-Null
New-NetFirewallRule -DisplayName "$rulePrefix-App-Out" -Direction Outbound -Program $TargetExe -Action Allow -Profile Any -Protocol Any | Out-Null
New-NetFirewallRule -DisplayName "$rulePrefix-Direct-TCP" -Direction Inbound -Protocol TCP -LocalPort 21118 -Action Allow -Profile Any | Out-Null
New-NetFirewallRule -DisplayName "$rulePrefix-LAN-UDP" -Direction Inbound -Protocol UDP -LocalPort 21116,21119 -Action Allow -Profile Private,Domain | Out-Null

if (-not $SkipPowerPolicy) {
    Write-Host "[电源策略] 已设置接通电源时不自动休眠/睡眠，确保寝室主机随时在线（可随时在系统电源设置改回）" -ForegroundColor Gray
    powercfg /change standby-timeout-ac 0 | Out-Null
    powercfg /change hibernate-timeout-ac 0 | Out-Null
}

Write-Host ""
Write-Host "安装完成！" -ForegroundColor Green
Write-Host "  服务状态 : $($svc.Status)"
Write-Host "  安装目录 : $TargetExe"
Write-Host "  核心收益 :"
Write-Host "    1) 彻底解除 Windows UIPI 权限拦截 -> Mac 可直接操控 VMware Workstation / Hyper-V / 管理员窗口"
Write-Host "    2) 保留 GPU 硬件零拷贝编码（高刷低延迟）"
Write-Host "    3) 已放行防火墙入站/出站与 IPv6/UDP，大幅提升 P2P 直连成功率、减少服务器中继流量"
Write-Host ""
Write-Host "正在启动 RustDesk 主界面..." -ForegroundColor Cyan
Start-Process -FilePath $TargetExe
} finally {
    Stop-Transcript | Out-Null
}
