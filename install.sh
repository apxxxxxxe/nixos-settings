#!/bin/sh
# clone したリポジトリを /etc/nixos に配置する。
# インストーラーが生成した hardware-configuration.nix はリポジトリ側に移して使う
# (マシン固有のため git 管理外)。
set -eu

wd=$(realpath "$(dirname "$0")")

if [ "$wd" = /etc/nixos ]; then
  echo 'nothing to do'
  exit 0
fi

if [ ! -f /etc/nixos/hardware-configuration.nix ]; then
  echo 'error: /etc/nixos/hardware-configuration.nix がありません。先に nixos-generate-config を実行してください。' >&2
  exit 1
fi

# configuration.nix と hardware-configuration.nix 以外のファイルがあると
# rmdir に失敗し、リポジトリが /etc/nixos の中に移動されてしまうので事前に止める
others=$(find /etc/nixos -mindepth 1 -maxdepth 1 \
  ! -name configuration.nix ! -name hardware-configuration.nix)
if [ -n "$others" ]; then
  echo 'error: /etc/nixos に想定外のファイルがあります。退避してから再実行してください:' >&2
  echo "$others" >&2
  exit 1
fi

if [ -f /etc/nixos/configuration.nix ]; then
  sudo mv /etc/nixos/configuration.nix "$wd/configuration.nix.bak"
fi
sudo mv /etc/nixos/hardware-configuration.nix "$wd/"

sudo rmdir /etc/nixos
sudo mv "$wd" /etc/nixos

cat <<'EOF'
do not forget checking the bootloader setting in configuration.nix
(元の設定は /etc/nixos/configuration.nix.bak を参照)

hardware-configuration.nix は git 管理外なので、リビルドは path: 形式で行うこと:
  sudo nixos-rebuild switch --flake path:/etc/nixos#nixos
EOF
