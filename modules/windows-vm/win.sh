# win: Windows VM 管理コマンド (modules/windows-vm/default.nix から生成)
# 以下の変数は Nix 側で先頭に定義される:
#   WIN_NAME WIN_DATA_DIR WIN_SNAP_DIR WIN_SHARED_DIR WIN_PROVISION_SRC WIN_RDP_PORT WIN_IMAGE
#   WIN_USER WIN_PASSWORD

UNIT="podman-${WIN_NAME}.service"

usage() {
  cat <<EOF
使い方: win <command> [args]

  start                 VM を起動
  stop                  VM を停止 (Windows を正常シャットダウン)
  status                サービスの状態を表示
  rdp [xfreerdp args]   RDP で接続 (127.0.0.1:${WIN_RDP_PORT})
  web                   Web VNC (http://127.0.0.1:8006) を開く

  snapshot [name]       VM を停止してディスクを保存 (name 省略時は日時)
  snapshots             スナップショット一覧
  restore <name> [-y]   スナップショットに戻す (現在の状態は失われる)
  delete <name> [-y]    スナップショットを削除
  reset [-y] [--no-snapshot]
                        VM を削除して再インストール可能にする
                        (既定では削除前に pre-reset-<日時> を自動保存)

  provision             宣言した winget 設定を共有フォルダに配置し、
                        既存 VM へ再適用する手順を表示

  データ:         ${WIN_DATA_DIR}
  スナップショット: ${WIN_SNAP_DIR}
  共有フォルダ:   ${WIN_SHARED_DIR} (Windows 側: デスクトップの Shared / Z:)
  イメージ:       ${WIN_IMAGE}
EOF
}

die() { echo "エラー: $*" >&2; exit 1; }

# root が必要なコマンドは sudo で自分自身を再実行する
need_root() {
  if [ "$(id -u)" -ne 0 ]; then
    exec sudo "$0" "$@"
  fi
}

is_running() { systemctl is-active --quiet "$UNIT"; }

confirm() {
  local yes="$1" msg="$2" ans
  [ "$yes" = 1 ] && return 0
  read -r -p "$msg [y/N] " ans
  [ "$ans" = y ] || [ "$ans" = Y ] || die "中止しました"
}

valid_name() {
  [[ "$1" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || die "名前に使えるのは英数字と . _ - のみです: $1"
}

# VM の状態ファイル (ダウンロード済み ISO を除く) を NUL 区切りで列挙
state_entries() {
  find "$WIN_DATA_DIR" -mindepth 1 -maxdepth 1 ! -name '*.iso' -print0
}

has_state() {
  [ -n "$(find "$WIN_DATA_DIR" -mindepth 1 -maxdepth 1 ! -name '*.iso' -print -quit)" ]
}

bytes_of_state() {
  state_entries | du -sc --block-size=1 --files0-from=- | tail -n1 | cut -f1
}

clear_state() {
  state_entries | xargs -0 -r rm -rf --
}

stop_vm() {
  if is_running; then
    echo "VM を停止しています (最大 2 分)..."
    systemctl stop "$UNIT"
  fi
}

refresh_provision() {
  local dest="${WIN_SHARED_DIR}/provision"
  rm -rf "$dest"
  mkdir -p "$dest"
  cp -r --no-preserve=mode,ownership "${WIN_PROVISION_SRC}"/. "$dest"/
  chmod -R a+rX "$dest"
}

do_snapshot() {
  local name="${1:-$(date +%Y%m%d-%H%M%S)}"
  valid_name "$name"
  local dest="${WIN_SNAP_DIR}/${name}" tmp="${WIN_SNAP_DIR}/.tmp-${name}"
  [ -e "$dest" ] && die "スナップショットは既に存在します: $name"
  has_state || die "保存する VM データがありません (${WIN_DATA_DIR})"

  mkdir -p "$WIN_SNAP_DIR"
  local was_running=0
  is_running && was_running=1
  stop_vm

  local need avail
  need=$(bytes_of_state)
  avail=$(df --output=avail -B1 "$WIN_SNAP_DIR" | tail -n1 | tr -d ' ')
  if [ "$need" -ge "$avail" ]; then
    [ "$was_running" = 1 ] && systemctl start "$UNIT"
    die "空き容量が不足しています (必要: $(numfmt --to=iec "$need"), 空き: $(numfmt --to=iec "$avail"))"
  fi

  echo "スナップショット '$name' を作成しています ($(numfmt --to=iec "$need"))..."
  rm -rf "$tmp"
  mkdir -p "$tmp"
  state_entries | xargs -0 -r cp -a --sparse=always --reflink=auto -t "$tmp" --
  {
    echo "created=$(date -Iseconds)"
    echo "image=${WIN_IMAGE}"
    echo "size=${need}"
  } > "$tmp/.snapshot-meta"
  mv "$tmp" "$dest"
  echo "完了: $dest"

  if [ "$was_running" = 1 ]; then
    echo "VM を再起動します..."
    systemctl start "$UNIT"
  fi
}

do_list() {
  [ -d "$WIN_SNAP_DIR" ] || { echo "スナップショットはありません"; return; }
  local found=0 d name created image size
  printf '%-32s %-26s %8s  %s\n' NAME CREATED SIZE IMAGE
  for d in "$WIN_SNAP_DIR"/*/; do
    [ -d "$d" ] || continue
    found=1
    name=$(basename "$d")
    created="-"; image="-"
    if [ -r "$d/.snapshot-meta" ]; then
      created=$(sed -n 's/^created=//p' "$d/.snapshot-meta")
      image=$(sed -n 's/^image=//p' "$d/.snapshot-meta")
    fi
    size=$(du -sh "$d" 2>/dev/null | cut -f1)
    printf '%-32s %-26s %8s  %s\n' "$name" "$created" "$size" "$image"
  done
  [ "$found" = 1 ] || echo "(なし)"
}

do_restore() {
  local name="${1:-}" yes="${2:-0}"
  [ -n "$name" ] || die "スナップショット名を指定してください (win snapshots で一覧)"
  valid_name "$name"
  local src="${WIN_SNAP_DIR}/${name}"
  [ -d "$src" ] || die "スナップショットがありません: $name"

  confirm "$yes" "現在の VM の状態を破棄して '$name' に戻します。よろしいですか? (先に win snapshot で保存できます)"
  local was_running=0
  is_running && was_running=1
  stop_vm

  echo "'$name' を復元しています..."
  clear_state
  find "$src" -mindepth 1 -maxdepth 1 ! -name '.snapshot-meta' -print0 \
    | xargs -0 -r cp -a --sparse=always --reflink=auto -t "$WIN_DATA_DIR" --
  echo "完了"

  if [ "$was_running" = 1 ]; then
    echo "VM を再起動します..."
    systemctl start "$UNIT"
  fi
}

do_delete() {
  local name="${1:-}" yes="${2:-0}"
  [ -n "$name" ] || die "スナップショット名を指定してください"
  valid_name "$name"
  local target="${WIN_SNAP_DIR}/${name}"
  [ -d "$target" ] || die "スナップショットがありません: $name"
  confirm "$yes" "スナップショット '$name' を削除します。よろしいですか?"
  rm -rf -- "$target"
  echo "削除しました: $name"
}

do_reset() {
  local yes=0 snap=1 arg
  for arg in "$@"; do
    case "$arg" in
      -y) yes=1 ;;
      --no-snapshot) snap=0 ;;
      *) die "不明な引数: $arg" ;;
    esac
  done

  if ! has_state; then
    echo "VM データはありません。win start でインストールが始まります。"
    return
  fi

  if [ "$snap" = 1 ]; then
    confirm "$yes" "VM を削除します (削除前に pre-reset スナップショットを保存します)。よろしいですか?"
    stop_vm  # 先に止めておき、スナップショット後に再起動させない
    do_snapshot "pre-reset-$(date +%Y%m%d-%H%M%S)"
  else
    confirm "$yes" "スナップショットを取らずに VM を完全に削除します。よろしいですか?"
  fi
  stop_vm
  clear_state
  echo "VM を削除しました (ダウンロード済み ISO は保持)。win start で再インストールします。"
}

do_provision() {
  refresh_provision
  cat <<EOF
共有フォルダに最新の設定を配置しました: ${WIN_SHARED_DIR}/provision

Windows 側で次のいずれかを実行すると、今の VM に宣言した設定を再適用します:
  - エクスプローラーで Z:\\provision\\provision.bat をダブルクリック
    (管理者権限の確認が出ます)

winget configure は冪等なので、不足しているパッケージだけが追加されます。
EOF
}

cmd="${1:-help}"
[ $# -gt 0 ] && shift

case "$cmd" in
  start)
    need_root start "$@"
    systemctl start "$UNIT"
    echo "起動しました。進捗: win web / 接続: win rdp"
    ;;
  stop)
    need_root stop "$@"
    stop_vm
    ;;
  status)
    systemctl status "$UNIT" --no-pager || true
    ;;
  rdp)
    # /d: (空) でローカルアカウント扱いになり Domain の入力を省略、/p: でパスワード入力も省略
    exec xfreerdp "/v:127.0.0.1:${WIN_RDP_PORT}" "/u:${WIN_USER}" /d: "/p:${WIN_PASSWORD}" \
      /dynamic-resolution /sound /microphone "$@"
    ;;
  web)
    exec xdg-open http://127.0.0.1:8006
    ;;
  snapshot)
    need_root snapshot "$@"
    do_snapshot "${1:-}"
    ;;
  snapshots|list)
    need_root snapshots
    do_list
    ;;
  restore)
    need_root restore "$@"
    yes=0; [ "${2:-}" = -y ] && yes=1
    do_restore "${1:-}" "$yes"
    ;;
  delete)
    need_root delete "$@"
    yes=0; [ "${2:-}" = -y ] && yes=1
    do_delete "${1:-}" "$yes"
    ;;
  reset)
    need_root reset "$@"
    do_reset "$@"
    ;;
  provision)
    need_root provision "$@"
    do_provision
    ;;
  help|-h|--help)
    usage
    ;;
  *)
    usage
    exit 1
    ;;
esac
