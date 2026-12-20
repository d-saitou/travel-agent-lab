<#
.SYNOPSIS
    旅行履歴・提案エージェント WSLインスタンス・開発環境構築スクリプト
.DESCRIPTION
    以下の開発環境構築処理を実行する：
    1. システム要件チェック（WSL）
    2. WSL インスタンス構築
.NOTES
    - 実行前に .env.example をコピーして .env を作成し、設定等を環境に合わせて変更すること。
.EXAMPLE
    .\bootstrap-dev-env-wsl.ps1
#>
$ErrorActionPreference = "Stop"
$ScriptName = $MyInvocation.MyCommand.Name

<#
.SYNOPSIS
    ログメッセージコンソール出力
.PARAMETER Level
    ログレベル文字列
.PARAMETER Message
    出力メッセージ文字列
.DESCRIPTION
    タイムスタンプとログレベルを付与してコンソールに出力する。例: [2026-04-01 12:00:00][INFO] メッセージ
#>
function Write-Log {
  param(
    [Parameter(Mandatory = $true)]
    [ValidateSet("INFO", "WARN", "ERROR")]
    [string]$Level,
    [Parameter(Mandatory = $true)]
    [AllowEmptyString()]
    [string]$Message
  )
  $text = "[$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')][$Level][$ScriptName] $Message"
  $esc = [char]27  # ANSI エスケープ（PS 5.1 では `e が使えない）
  switch ($Level) {
    "WARN"  { Write-Host "$esc[38;5;208m$text$esc[0m" }  # オレンジ
    "ERROR" { Write-Host "$esc[31m$text$esc[0m" }        # 赤
    default { Write-Host $text -ForegroundColor Gray }
  }
}

<#
.SYNOPSIS
    改行コード CRLF → LF 変換
.PARAMETER Path
    変換対象ファイルパス
.DESCRIPTION
    ファイル内の CRLF を LF に変換して上書きする。WSL 内で使用するファイル用。
    バイト単位で置換するため、文字エンコーディング (BOM 含む) は変更されない。CRLF が含まれない場合は書き込まない。
#>
function Convert-LineEndingToLf {
  param([string]$Path)
  $fullPath = (Resolve-Path $Path).Path
  $bytes = [System.IO.File]::ReadAllBytes($fullPath)
  $converted = New-Object System.Collections.Generic.List[byte] ($bytes.Length)
  for ($i = 0; $i -lt $bytes.Length; $i++) {
    if ($bytes[$i] -eq 0x0D -and ($i + 1) -lt $bytes.Length -and $bytes[$i + 1] -eq 0x0A) {
      continue
    }
    $converted.Add($bytes[$i])
  }
  if ($converted.Count -eq $bytes.Length) {
    return
  }
  Write-Log "INFO" "改行コード CRLF → LF 変換... ($fullPath)"
  [System.IO.File]::WriteAllBytes($fullPath, $converted.ToArray())
}

<#
.SYNOPSIS
    システム要件チェック（WSL）
.DESCRIPTION
    以下のシステム要件が満たされているかチェックする：
    - WSL がインストールされていること
#>
function Test-SystemRequirements {
  Write-Log "INFO" "システムチェック..."

  if (!(Get-Command wsl -ErrorAction SilentlyContinue)) {
    throw "WSL が未インストールです"
  }

  wsl --version | Out-Null
  if ($LASTEXITCODE -ne 0) {
    throw "WSL が未インストール、またはバージョンが古い可能性があります (wsl --install または wsl --update を実行してください)"
  }
}

<#
.SYNOPSIS
    .env 環境変数読み込み
.PARAMETER Path
    .env ファイルパス
.DESCRIPTION
    指定された .env ファイルから環境変数を読み込み、PowerShell の環境変数として設定する。
#>
function Read-Env {
  param($Path = (Join-Path $PSScriptRoot "..\.env"))
  Write-Log "INFO" ".env 環境変数読み込み..."
  if (!(Test-Path $Path)) {
    throw ".env が見つかりません"
  }
  Convert-LineEndingToLf $Path

  Get-Content $Path -Encoding UTF8 | ForEach-Object {
    if ($_ -match "^\s*#") { return }
    if ($_ -match "^\s*$") { return }
    if ($_ -notmatch "=") { return }
    $key, $value = $_ -split "=", 2
    $key = $key.Trim()
    $value = $value.Trim().Trim("'").Trim('"')
    if ($key) {
      [System.Environment]::SetEnvironmentVariable($key, $value)
    }
  }
}

<#
.SYNOPSIS
    必須環境変数チェック
.DESCRIPTION
    環境構築に必要な環境変数が設定されているかチェックする。
#>
function Test-RequiredEnv {
  $requiredKeys = @("WSL_INSTANCE_NAME", "WSL_INSTANCE_PATH", "WSL_DISTRIBUTION")
  $missingKeys = @($requiredKeys | Where-Object {
    [string]::IsNullOrWhiteSpace([System.Environment]::GetEnvironmentVariable($_))
  })
  if ($missingKeys.Count -gt 0) {
    throw ".env 必須項目未設定 ($($missingKeys -join ', '))"
  }
}

<#
.SYNOPSIS
    WSL インスタンス存在確認
.PARAMETER Name
    WSL インスタンス名
.DESCRIPTION
    指定した名前の WSL インスタンスが存在するかを返す。
#>
function Test-WSLInstanceExists {
  param([string]$Name)
  # wsl -l の出力は UTF-16 のため、文字化けで混入する NUL 文字を除去して比較する
  $wslList = wsl -l -q | Out-String
  $names = $wslList -replace "`0", "" -split "`r`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne "" }
  return [bool]($names -contains $Name)
}

<#
.SYNOPSIS
    WSL インスタンス構築
.DESCRIPTION
    WSL インスタンスが存在しない場合、新しいインスタンスを作成する。
#>
function Install-WSLInstance {
  if (Test-WSLInstanceExists $env:WSL_INSTANCE_NAME) {
    return
  }
  $parentPath = Split-Path -Parent $env:WSL_INSTANCE_PATH
  if (!(Test-Path $parentPath)) {
    New-Item -ItemType Directory -Path $parentPath | Out-Null
  }

  Write-Log "INFO" "WSL インスタンス作成... (${env:WSL_INSTANCE_NAME})"
  wsl --install $env:WSL_DISTRIBUTION --name $env:WSL_INSTANCE_NAME --location $env:WSL_INSTANCE_PATH --no-launch
  if ($LASTEXITCODE -ne 0) {
    throw "WSL インスタンス作成失敗 (WSL が古い場合は wsl --update を実行してください)"
  }
}

# メイン処理
try {
  Write-Log "INFO" "セットアップ開始..."

  Test-SystemRequirements
  Read-Env
  Test-RequiredEnv
  Install-WSLInstance

  Write-Log "INFO" "セットアップ完了"
} catch {
  Write-Log "ERROR" $_.Exception.Message
  exit 1
}
