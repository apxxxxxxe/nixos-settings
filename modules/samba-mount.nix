# Samba (CIFS) 共有をマウントする汎用モジュール
# 環境依存の値 (サーバー・共有名・認証情報パス) は git 管理外の local.nix で指定する。
#
# 例 (local.nix):
#   services.sambaMount = {
#     enable = true;
#     mounts."/mnt/smbdir" = {
#       device = "//192.168.0.205/smbdir";
#       credentials = "/etc/samba/smbdir-credentials";
#     };
#   };
#
# 認証情報ファイル (root:root 0600):
#   username=xxx
#   password=yyy
# /etc/nixos 配下に置くと path: flake 経由で Nix store (誰でも読める) にコピーされるので不可。
{ config, lib, pkgs, ... }:

let
  cfg = config.services.sambaMount;

  mountOpts = { ... }: {
    options = {
      device = lib.mkOption {
        type = lib.types.str;
        example = "//192.168.0.205/share";
        description = "マウントする共有 (//host/share)";
      };
      credentials = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        example = "/etc/samba/share-credentials";
        description = "認証情報ファイルのパス。null ならゲスト接続";
      };
      uid = lib.mkOption {
        type = lib.types.int;
        default = 1000;
        description = "マウントしたファイルの所有ユーザー";
      };
      gid = lib.mkOption {
        type = lib.types.int;
        default = 100;
        description = "マウントしたファイルの所有グループ";
      };
      automount = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "true: 初回アクセス時にマウント / false: 起動時にマウント";
      };
      extraOptions = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        description = "追加の mount オプション";
      };
    };
  };
in
{
  options.services.sambaMount = {
    enable = lib.mkEnableOption "Samba (CIFS) 共有のマウント";
    mounts = lib.mkOption {
      type = lib.types.attrsOf (lib.types.submodule mountOpts);
      default = { };
      description = "マウントポイント → 共有の設定";
    };
  };

  config = lib.mkIf cfg.enable {
    environment.systemPackages = [ pkgs.cifs-utils ];

    fileSystems = lib.mapAttrs (_: m: {
      inherit (m) device;
      fsType = "cifs";
      options =
        (if m.credentials != null then [ "credentials=${m.credentials}" ] else [ "guest" ])
        ++ [
          "uid=${toString m.uid}"
          "gid=${toString m.gid}"
          "file_mode=0644"
          "dir_mode=0755"
          "iocharset=utf8"
          # サーバー不在でも起動をブロックしない
          "nofail"
          "_netdev"
          "x-systemd.device-timeout=5s"
          "x-systemd.mount-timeout=5s"
        ]
        ++ lib.optionals m.automount [
          "noauto"
          "x-systemd.automount"
          "x-systemd.idle-timeout=600"
        ]
        ++ m.extraOptions;
    }) cfg.mounts;
  };
}
