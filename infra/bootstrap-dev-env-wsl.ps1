<#
.SYNOPSIS
    旅行履歴・提案エージェント WSLインスタンス・開発環境構築スクリプト
.DESCRIPTION
    以下の開発環境構築処理を実行する：
    1. システム要件チェック（WSL, VS Code, VS Code Remote Development）
    2. WSL インスタンス構築
    3. WSL インスタンスプロビジョニング実行 (/infra/provision/provision-dev-env.sh)
    4. WSL 初回セットアップ完了処理
    5. VS Code リモートセッション起動
.NOTES
    - 実行前に .env.example をコピーして .env を作成し、設定等を環境に合わせて変更すること。
    - 実行前に .env.secrets.example をコピーして .env.secrets を作成し、機密情報を設定すること。
    - 環境構築完了後、.env.secrets は直ちに削除すること。
.PARAMETER SecretsPath
    .env.secrets ファイルパス
.EXAMPLE
    .\bootstrap-dev-env-wsl.ps1 -SecretsPath C:\wsl\.env.secrets
#>
param(
  [Parameter(Mandatory = $true)]
  [string]$SecretsPath
)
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
    Windows パス → WSL 内マウントパス変換
.PARAMETER WindowsPath
    Windows パス
.DESCRIPTION
    Windows のパスを WSL 内でアクセス可能なマウントパスに変換する。例: C:\path\to\dir → /mnt/c/path/to/dir
    ドライブレター形式のパスのみ変換対象。UNC パス (\\server\share) は変換されず、区切り文字のみ置換して返す。
#>
function Convert-WindowsPathToWsl {
  param([string]$WindowsPath)
  $path = $WindowsPath -replace "\\", "/"
  if ($path -match "^([A-Za-z]):(?<rest>.*)") {
    $drive = $Matches[1].ToLower()
    $rest = $Matches['rest']
    return "/mnt/$drive$($rest.TrimEnd('/'))"
  }
  return $path
}

<#
.SYNOPSIS
    システム要件チェック（WSL, VS Code, VS Code Remote Development）
.DESCRIPTION
    以下のシステム要件が満たされているかチェックする：
    - WSL がインストールされていること
    - VS Code がインストールされていること
    - VS Code Remote Development 拡張がインストールされていること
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

  if (!(Get-Command code -ErrorAction SilentlyContinue)) {
    throw "VS Code が見つかりません"
  }

  $isInstalledRemoteExt = code --list-extensions | Select-String "ms-vscode-remote.vscode-remote-extensionpack"
  if (!$isInstalledRemoteExt) {
    throw "VS Code に拡張 (ms-vscode-remote.vscode-remote-extensionpack) がインストールされていません"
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
  $requiredKeys = @("WSL_INSTANCE_NAME", "WSL_INSTANCE_PATH", "WSL_DISTRIBUTION", "APP_USER_NAME", "GIT_REPO_NAME")
  $missingKeys = @($requiredKeys | Where-Object {
    [string]::IsNullOrWhiteSpace([System.Environment]::GetEnvironmentVariable($_))
  })
  if ($missingKeys.Count -gt 0) {
    throw ".env 必須項目未設定 ($($missingKeys -join ', '))"
  }
}

<#
.SYNOPSIS
    .env.secrets 検証
.PARAMETER Path
    .env.secrets ファイルパス
.DESCRIPTION
    .env.secrets が存在していることを検証し、改行コードを LF に変換して絶対パスを返す。
#>
function Initialize-EnvSecrets {
  param([string]$Path)
  Write-Log "INFO" ".env.secrets 検証..."
  if (!(Test-Path $Path -PathType Leaf)) {
    throw ".env.secrets が見つかりません ($Path)"
  }
  $fullPath = (Resolve-Path $Path).Path
  Convert-LineEndingToLf $fullPath
  return $fullPath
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

<#
.SYNOPSIS
    WSL インスタンスプロビジョニング実行 (./provision-dev-env.sh)
.PARAMETER SecretsFullPath
    .env.secrets ファイル絶対パス
#>
function Invoke-ProvisionScript {
  param([string]$SecretsFullPath)
  Write-Log "INFO" "WSL インスタンスプロビジョニング実行..."
  $scriptWslPath = Convert-WindowsPathToWsl (Join-Path $PSScriptRoot "provision/provision-dev-env.sh")
  $secretsWslPath = Convert-WindowsPathToWsl $SecretsFullPath
  wsl -d $env:WSL_INSTANCE_NAME -u root -e bash "$scriptWslPath" "$secretsWslPath" "--no-secrets-warning"
  if ($LASTEXITCODE -ne 0) {
    throw "WSL インスタンスプロビジョニング実行失敗"
  }
}

<#
.SYNOPSIS
    WSL インスタンス停止
.DESCRIPTION
    WSL インスタンスを停止する。
    設定変更後にインスタンスの状態をリセットするために使用する。
#>
function Stop-WSLInstance {
  Write-Log "INFO" "WSL インスタンス停止... (${env:WSL_INSTANCE_NAME})"
  wsl --terminate $env:WSL_INSTANCE_NAME
  if ($LASTEXITCODE -ne 0) {
    Write-Log "WARN" "WSL インスタンス停止失敗。処理続行..."
  }
}

<#
.SYNOPSIS
    WSL 初回セットアップ完了処理
.DESCRIPTION
    Ubuntu の初回セットアップを標準入力なしで完了させ、既定ユーザーで起動できることを確認する。
    初回は getpwuid(1000) エラーが表示される場合があるため、終了コードでは判定しない。
#>
function Complete-WSLFirstRun {
  Write-Log "INFO" "WSL 初回セットアップ完了処理..."
  $emptyInput = [System.IO.Path]::GetTempFileName()
  try {
    $process = Start-Process wsl -ArgumentList "-d", $env:WSL_INSTANCE_NAME -RedirectStandardInput $emptyInput -NoNewWindow -PassThru
    if (!$process.WaitForExit(300000)) {
      $process.Kill()
      throw "WSL 初回セットアップ完了処理タイムアウト"
    }
  } finally {
    Remove-Item $emptyInput -Force
  }
  Write-Log "INFO" "WSL 初回セットアップ完了処理終了 (getpwuid(1000) エラーは無視してください)"

  Write-Log "INFO" "WSL 既定ユーザー確認..."
  $defaultUser = (wsl -d $env:WSL_INSTANCE_NAME -- whoami | Out-String).Trim()
  if ($defaultUser -ne $env:APP_USER_NAME) {
    throw "WSL 既定ユーザー不正 ($defaultUser)"
  }
  Write-Log "INFO" "WSL 既定ユーザー確認終了 ($defaultUser)"
}

<#
.SYNOPSIS
    VS Code リモートセッション起動
.DESCRIPTION
    VS Code を起動し、WSL インスタンスとのリモートセッションを開始する。
#>
function Start-VSCode {
  Write-Log "INFO" "VS Code起動..."
  $targetWorkspace = "/home/$($env:APP_USER_NAME)/$($env:GIT_REPO_NAME)/travel-agent-lab.code-workspace"
  code --remote wsl+$($env:WSL_INSTANCE_NAME) $targetWorkspace
  if ($LASTEXITCODE -ne 0) {
    Write-Log "WARN" "VS Code 起動失敗"
  }
}

<#
.SYNOPSIS
    .env.secrets 削除警告表示
.PARAMETER Path
    .env.secrets ファイルパス
.DESCRIPTION
    .env.secrets の即時削除を強調して警告表示する。
#>
function Show-SecretsWarning {
  param([string]$Path)
  Write-Log "WARN" ""
  Write-Log "WARN" ".env.secrets を直ちに削除してください！"
  Write-Log "WARN" "平文の機密情報が残っています。"
  Write-Log "WARN" "対象: $Path"
  Write-Log "WARN" ""
}

# メイン処理
$secretsFullPath = $null
try {
  Write-Log "INFO" "セットアップ開始..."

  Test-SystemRequirements
  Read-Env
  Test-RequiredEnv
  $secretsFullPath = Initialize-EnvSecrets $SecretsPath
  Install-WSLInstance
  Invoke-ProvisionScript $secretsFullPath
  Stop-WSLInstance
  Complete-WSLFirstRun
  Start-VSCode

  Write-Log "INFO" "セットアップ完了"
} catch {
  Write-Log "ERROR" $_.Exception.Message
  exit 1
} finally {
  if ($secretsFullPath) {
    Show-SecretsWarning $secretsFullPath
  }
}
