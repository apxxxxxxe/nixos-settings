#!/usr/bin/env bash
# Samba (CIFS) マウント設定を対話的に作成し、local.nix に書き込む。
#   - 認証情報は /etc/samba 配下に root:root 0600 で保存する
#     (/etc/nixos 配下は path: flake 経由で Nix store にコピーされるので置かない)
#   - local.nix にはマウントポイントごとにマーカーで囲んだブロックを書き込む。
#     同じマウントポイントで再実行すると上書きする
#
# 使い方:
#   ./samba-setup.sh            マウントを追加 / 更新 (対話)
#   ./samba-setup.sh list       設定済みのマウントを表示
#   ./samba-setup.sh remove /mnt/share
#                               マウントを local.nix から削除
set -euo pipefail

nixos_dir=$(realpath "$(dirname "$0")")
local_nix="$nixos_dir/local.nix"
marker_begin='# >>> samba-setup:'
marker_end='# <<< samba-setup:'

die() { echo "error: $*" >&2; exit 1; }

ask() { # ask <変数名> <プロンプト> [デフォルト]
  local __var=$1 __prompt=$2 __default=${3-} __ans
  if [ -n "$__default" ]; then
    read -rp "$__prompt [$__default]: " __ans
    __ans=${__ans:-$__default}
  else
    read -rp "$__prompt: " __ans
  fi
  printf -v "$__var" '%s' "$__ans"
}

confirm() { # confirm <プロンプト> <y|n (デフォルト)>
  local ans hint=$([ "$2" = y ] && echo Y/n || echo y/N)
  read -rp "$1 [$hint]: " ans
  ans=${ans:-$2}
  [[ $ans =~ ^[Yy] ]]
}

# Nix 文字列に埋め込む値の検査 (エスケープが必要な文字や空白を拒否)
check_nix_safe() {
  [[ $2 =~ ^[A-Za-z0-9._/:@+-]+$ ]] || die "$1 に使えない文字が含まれています: '$2'"
}

# マーカーで囲まれていない sambaMount 設定 (手書き) があるか
has_unmanaged() {
  [ -f "$local_nix" ] || return 1
  awk -v b="$marker_begin" -v e="$marker_end" '
    index($0, b) { inside = 1; next }
    index($0, e) { inside = 0; next }
    !inside && /sambaMount/ { found = 1 }
    END { exit !found }
  ' "$local_nix"
}

# 指定マウントポイントのブロックを除いた内容を出力
strip_block() {
  awk -v b="$marker_begin $1 >>>" -v e="$marker_end $1 <<<" '
    { line = $0; sub(/^[ \t]+/, "", line); sub(/[ \t]+$/, "", line) }
    line == b { skip = 1; next }
    line == e { skip = 0; next }
    !skip
  ' "$local_nix"
}

# 指定マウントポイントのブロックを出力
show_block() {
  awk -v b="$marker_begin $1 >>>" -v e="$marker_end $1 <<<" '
    { line = $0; sub(/^[ \t]+/, "", line); sub(/[ \t]+$/, "", line) }
    line == b { p = 1 }
    p { print }
    line == e { p = 0 }
  ' "$local_nix"
}

list_mounts() {
  [ -f "$local_nix" ] || return 0
  sed -n "s|^[[:space:]]*$marker_begin \(.*\) >>>[[:space:]]*$|\1|p" "$local_nix"
}

# 新しい内容を差分表示し、確認のうえ local.nix に書き込む
apply_local_nix() {
  local new=$1
  echo
  echo "--- local.nix の変更内容 ---"
  if [ -f "$local_nix" ]; then
    diff -u --label local.nix --label local.nix "$local_nix" "$new" || true
  else
    cat "$new"
  fi
  echo "----------------------------"
  confirm "local.nix に書き込みますか?" y || { rm -f "$new"; echo "中止しました"; exit 1; }
  if [ -f "$local_nix" ]; then
    cat "$new" > "$local_nix"   # 所有者・パーミッションを維持
    rm -f "$new"
  else
    mv "$new" "$local_nix"
  fi
  echo "local.nix を更新しました"
}

offer_rebuild() {
  echo
  if confirm "nixos-rebuild switch を実行しますか?" n; then
    sudo nixos-rebuild switch --flake "path:$nixos_dir#nixos"
  else
    echo "反映するには: sudo nixos-rebuild switch --flake path:$nixos_dir#nixos"
  fi
}

cmd_add() {
  if has_unmanaged; then
    die "local.nix にスクリプト管理外の sambaMount 設定があります。手で編集するか、削除してから再実行してください。"
  fi

  local server share mountpoint user domain="" password password2 cred automount_nix
  ask server "サーバー (ホスト名 / IP)"
  [ -n "$server" ] || die "サーバーは必須です"
  check_nix_safe サーバー "$server"

  ask share "共有名"
  [ -n "$share" ] || die "共有名は必須です"
  check_nix_safe 共有名 "$share"

  ask mountpoint "マウントポイント" "/mnt/$share"
  [[ $mountpoint == /* ]] || die "マウントポイントは絶対パスで指定してください"
  mountpoint=${mountpoint%/}
  check_nix_safe マウントポイント "$mountpoint"

  if list_mounts | grep -qxF -- "$mountpoint"; then
    echo "注意: $mountpoint は設定済みです。上書きします。"
  fi

  ask user "ユーザー名 (空欄でゲスト接続)"
  if [ -n "$user" ]; then
    ask domain "ドメイン / ワークグループ (任意)"
    read -rsp "パスワード: " password; echo
    read -rsp "パスワード (確認): " password2; echo
    [ "$password" = "$password2" ] || die "パスワードが一致しません"
    ask cred "認証情報ファイルの保存先" "/etc/samba/${share}-credentials"
    [[ $cred == /* ]] || die "認証情報ファイルは絶対パスで指定してください"
    [[ $cred == "$nixos_dir"/* ]] && die "$nixos_dir 配下は Nix store にコピーされるため使えません"
    check_nix_safe 認証情報ファイル "$cred"
  fi

  if confirm "初回アクセス時にマウントしますか? (n: 起動時にマウント)" y; then
    automount_nix=true
  else
    automount_nix=false
  fi

  # local.nix の新しい内容を組み立てる
  local new indent="  "
  new=$(mktemp "$nixos_dir/.local.nix.XXXXXX")
  trap 'rm -f "$new"' EXIT
  if [ -f "$local_nix" ]; then
    strip_block "$mountpoint" > "$new"
  else
    cat > "$new" <<'EOF'
# マシン固有の設定 (git 管理外)
{ ... }:
{
}
EOF
  fi

  local block
  block=$(cat <<EOF
$indent$marker_begin $mountpoint >>>
${indent}services.sambaMount.enable = true;
${indent}services.sambaMount.mounts."$mountpoint" = {
${indent}  device = "//$server/$share";
$(if [ -n "$user" ]; then echo "${indent}  credentials = \"$cred\";"; fi)
${indent}  uid = $(id -u);
${indent}  gid = $(id -g);
${indent}  automount = $automount_nix;
${indent}};
$indent$marker_end $mountpoint <<<
EOF
)
  block=$(printf '%s\n' "$block" | sed '/^$/d')

  # 最後の閉じ括弧 "}" の直前に挿入
  local last
  last=$(grep -n '^}[[:space:]]*$' "$new" | tail -n1 | cut -d: -f1)
  [ -n "$last" ] || die "local.nix の末尾に '}' が見つかりません。手で確認してください。"
  { head -n $((last - 1)) "$new"; printf '%s\n' "$block"; tail -n +"$last" "$new"; } > "$new.tmp"
  mv "$new.tmp" "$new"

  apply_local_nix "$new"
  trap - EXIT

  # 認証情報ファイル (root:root 0600)
  if [ -n "$user" ]; then
    echo
    echo "認証情報を $cred に保存します (sudo)"
    sudo install -d -m 755 -o root -g root "$(dirname "$cred")"
    {
      printf 'username=%s\npassword=%s\n' "$user" "$password"
      if [ -n "$domain" ]; then printf 'domain=%s\n' "$domain"; fi
    } | sudo sh -c 'umask 077; cat > "$1" && chown root:root "$1" && chmod 600 "$1"' sh "$cred"
    unset password password2
  fi
  offer_rebuild
}

cmd_remove() {
  local mountpoint=${1%/}
  [ -n "$mountpoint" ] || die "使い方: $0 remove <マウントポイント>"
  list_mounts | grep -qxF -- "$mountpoint" || die "$mountpoint は local.nix に設定されていません"

  local cred
  cred=$(show_block "$mountpoint" | sed -n 's/^[[:space:]]*credentials = "\(.*\)";/\1/p')

  local new
  new=$(mktemp "$nixos_dir/.local.nix.XXXXXX")
  trap 'rm -f "$new"' EXIT
  strip_block "$mountpoint" > "$new"
  apply_local_nix "$new"
  trap - EXIT

  if [ -n "$cred" ] && sudo test -f "$cred" && confirm "認証情報ファイル $cred も削除しますか?" n; then
    sudo rm -f "$cred"
    echo "$cred を削除しました"
  fi
  offer_rebuild
}

case "${1-add}" in
  add) cmd_add ;;
  list) list_mounts ;;
  remove) shift; cmd_remove "${1-}" ;;
  -h|--help) sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//' ;;
  *) die "不明なサブコマンド: $1 (add / list / remove)" ;;
esac
