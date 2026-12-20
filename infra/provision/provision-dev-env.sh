#!/bin/bash
# Name:
#   旅行履歴・提案エージェント 開発環境プロビジョニングスクリプト
# Description:
#   以下の開発環境構築処理を実行する：
#   1. システム要件チェック (root 権限、.env・.env.secrets 存在確認)
#   2. .env 環境変数読み込み
#   3. apt 本体更新 (脆弱性対応、APT 内部リトライ無効)
#   4. インストール済みパッケージ更新 (脆弱性対応)
#   5. Ansible インストール (未インストール時のみ)
#   6. yq インストール (未インストール時のみ)
#   7. Ansible 変数ファイル変換
#   8. Ansible Playbook (site.yml) 実行
# Usage:
#   ./provision-dev-env.sh <.env.secrets ファイルパス> [--no-secrets-warning]
#   --no-secrets-warning: .env.secrets 削除警告表示なし (呼び出し元で表示する場合に指定)
# Note:
#   - 実行前に .env.example をコピーして .env を作成し、設定等を環境に合わせて変更すること。
#   - 実行前に .env.secrets.example をコピーして .env.secrets を作成し、機密情報を設定すること。
#   - 環境構築完了後、.env.secrets は直ちに削除すること。
#   - root 権限で実行すること。
set -euo pipefail

# 変数定義
SCRIPT_NAME=$(basename "$0")
SCRIPT_DIR=$(cd "$(dirname "$0")"; pwd)
ANSIBLE_DIR="${SCRIPT_DIR}/ansible"
ENV_PATH="${SCRIPT_DIR}/../../.env"
ENV_SECRETS_PATH="${1:-}"
SECRETS_WARNING_OPTION="${2:-}"
ANSIBLE_VARS_PATH=""
YQ_TMP_PATH=""

# スクリプト終了処理
cleanup() {
  # 一時ファイル削除
  rm -f "${ANSIBLE_VARS_PATH}" "${YQ_TMP_PATH}"

  # .env.secrets 削除警告表示 (呼び出し元で表示する場合は省略)
  if [ "${SECRETS_WARNING_OPTION}" != "--no-secrets-warning" ] \
    && [ -n "${ENV_SECRETS_PATH}" ] && [ -f "${ENV_SECRETS_PATH}" ]; then
    show_secrets_warning
  fi
}
trap cleanup EXIT

# Description:
#   ログメッセージコンソール出力 (例: [2026-04-01 12:00:00][INFO] メッセージ)
# Arguments:
#   $1 - ログレベル (INFO、ERROR、等)
#   $2 - メッセージ
# Returns: なし
output_log() {
  local level="$1"
  local message="$2"
  local timestamp="$(date "+%Y-%m-%d %H:%M:%S")"
  local log_msg="[${timestamp}][${level}][${SCRIPT_NAME}] ${message}"
  local esc=$'\033'
  case "${level}" in
    ERROR) echo "${esc}[31m${log_msg}${esc}[0m" >&2 ;;
    WARN)  echo "${esc}[38;5;208m${log_msg}${esc}[0m" ;;
    *)     echo "${log_msg}" ;;
  esac
}

# Description:
#   システム要件チェック (root 権限、.env・.env.secrets 存在確認)
# Arguments:
#   なし
# Returns:
#   なし
test_system_requirements() {
  # 実行ユーザー判定
  if [ "$(id -u)" -ne 0 ]; then
    output_log "ERROR" "root 権限で実行してください"
    exit 1
  fi

  # .env ファイル存在確認
  if [ ! -f "${ENV_PATH}" ]; then
    output_log "ERROR" "${ENV_PATH} が見つかりません"
    exit 1
  fi

  # .env.secrets存在確認
  if [ -z "${ENV_SECRETS_PATH}" ] || [ ! -f "${ENV_SECRETS_PATH}" ]; then
    output_log "ERROR" ".env.secretsが見つかりません (引数: ${ENV_SECRETS_PATH:-未指定})"
    exit 1
  fi
}

# Description:
#   .env 環境変数読み込み
# Arguments:
#   なし
# Returns:
#   なし
read_env() {
  output_log "INFO" ".env 環境変数読み込み..."
  . "${ENV_PATH}"
}

# Description:
#   apt 本体更新 (脆弱性対応、APT 内部リトライ無効)
# Arguments:
#   なし
# Returns:
#   なし
upgrade_apt() {
  output_log "INFO" "apt 本体更新..."
  export DEBIAN_FRONTEND=noninteractive
  # パッケージ情報の取得失敗時は古い情報で続行せずエラー終了する
  apt-get -o Acquire::Retries=0 update --error-on=any
  apt-get -o Acquire::Retries=0 install -y --only-upgrade apt
}

# Description:
#   インストール済みパッケージ更新 (脆弱性対応)
# Arguments:
#   なし
# Returns:
#   なし
upgrade_packages() {
  output_log "INFO" "インストール済みパッケージ更新..."
  export DEBIAN_FRONTEND=noninteractive
  # apt パッケージの設定ファイルの変更確認で停止しないようにする
  apt-get -o Acquire::Retries=0 \
    -o Dpkg::Options::=--force-confdef \
    -o Dpkg::Options::=--force-confold \
    full-upgrade -y
  apt-get autoremove -y
  apt-get clean
}

# Description:
#   Ansible インストール (未インストール時のみ)
# Arguments:
#   なし
# Returns:
#   なし
install_ansible() {
  if ! command -v ansible >/dev/null 2>&1; then
    output_log "INFO" "Ansible インストール..."
    export DEBIAN_FRONTEND=noninteractive
    apt-get install -y ansible
  fi
}

# Description:
#   yq インストール (未インストール時のみ)
# Arguments:
#   なし
# Returns:
#   なし
install_yq() {
  if command -v yq >/dev/null 2>&1; then
    return
  fi
  output_log "INFO" "yq インストール..."

  if [ -z "${YQ_DOWNLOAD_URL:-}" ] || [ -z "${YQ_SHA256_CHECKSUM:-}" ]; then
    output_log "ERROR" ".env 未設定 (YQ_DOWNLOAD_URL, YQ_SHA256_CHECKSUM)"
    exit 1
  fi

  YQ_TMP_PATH=$(mktemp)
  wget -q "${YQ_DOWNLOAD_URL}" -O "${YQ_TMP_PATH}"
  if ! echo "${YQ_SHA256_CHECKSUM}  ${YQ_TMP_PATH}" | sha256sum -c --status -; then
    output_log "ERROR" "yq ダウンロードファイル SHA256 チェックサム不一致 (${YQ_DOWNLOAD_URL})"
    exit 1
  fi
  install -o root -g root -m 755 "${YQ_TMP_PATH}" /usr/bin/yq
}

# Description:
#   Ansible 変数ファイル変換
# Arguments:
#   なし
# Returns:
#   なし
convert_env_to_ansible() {
  output_log "INFO" "Ansible 変数ファイル変換..."
  ANSIBLE_VARS_PATH=$(mktemp /run/provision-ansible-vars.XXXXXX.yml)

  # .env / .env.secrets 結合 ※<(echo) は .env 末尾に改行がない場合の行連結防止
  cat "${ENV_PATH}" <(echo) "${ENV_SECRETS_PATH}" |
    # コメント行・空行除去
    grep -vE '^\s*#|^\s*$' |
    # "\" 二重化 ※yq にエスケープ文字として解釈させない
    sed 's/\\/\\\\/g' |
    # KEY=VALUE → YAML 変換
    yq -p=props -oy '
      # キー小文字変換 ※例: APP_UID → app_uid
      with_entries(.key |= downcase)
      # 二重引用符・単一引用符 (\x27) 除去
      | .[] |= sub("^\"(.*)\"$", "${1}")
      | .[] |= sub("^\x27(.*)\x27$", "${1}")
      # 全値文字列出力 ※yes や 0123 の型変換防止
      | .[] style = "double"
      # Jinja 記号内包値のみ !unsafe 付与 ※展開防止。全ての値に付与すると 0123 等が数値化される
      | (.[] | select(test("\{[{%#]"))) tag = "!unsafe"
    ' - > "${ANSIBLE_VARS_PATH}"
}

# Description:
#   Ansible Playbook (site.yml) 実行
# Arguments:
#   なし
# Returns:
#   なし
run_ansible_playbook() {
  output_log "INFO" "Ansible playbook 実行..."
  cd "${ANSIBLE_DIR}" || exit 1
  ansible-playbook -i inventory site.yml -e "@${ANSIBLE_VARS_PATH}"
}

# Description:
#   .env.secrets 削除警告表示
# Arguments:
#   なし
# Returns:
#   なし
show_secrets_warning() {
  output_log "WARN" ""
  output_log "WARN" ".env.secrets を直ちに削除してください！"
  output_log "WARN" "平文の機密情報が残っています。"
  output_log "WARN" "対象: ${ENV_SECRETS_PATH}"
  output_log "WARN" ""
}

# Description:
#   メイン処理
# Arguments:
#   なし
# Returns:
#   なし
main() {
  output_log "INFO" "セットアップ開始..."

  test_system_requirements
  read_env
  upgrade_apt
  upgrade_packages
  install_ansible
  install_yq
  convert_env_to_ansible
  run_ansible_playbook

  output_log "INFO" "セットアップ完了"
}

main
