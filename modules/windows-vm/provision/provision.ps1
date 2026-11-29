# provision.ps1
# 既存の Windows VM に、NixOS 側で宣言した winget 設定を再適用する
# provision.bat から管理者権限で実行される (Z:\provision からコピーした一時ディレクトリ上で)
#
# setup.ps1 (初回インストール用) と違い、winget configure のみを行う。
# winget configure は冪等なので何度実行してもよい。

#Requires -RunAsAdministrator

$ErrorActionPreference = "Stop"
$ConfigPath = Join-Path $PSScriptRoot "winget-config.yaml"

Write-Host "========================================" -ForegroundColor Cyan
Write-Host "Re-applying declarative WinGet configuration" -ForegroundColor Cyan
Write-Host "========================================" -ForegroundColor Cyan

if (-not (Test-Path $ConfigPath)) {
    Write-Host "Configuration file not found: $ConfigPath" -ForegroundColor Red
    exit 1
}

winget configure --enable

Write-Host "`nValidating configuration..." -ForegroundColor Yellow
winget configure validate $ConfigPath

Write-Host "`nApplying configuration (this may take a while)..." -ForegroundColor Yellow
winget configure -f $ConfigPath --accept-configuration-agreements --disable-interactivity

Write-Host "`nDone." -ForegroundColor Green
