# GUI のファイルマネージャ (Thunar)。フォルダとゴミ箱を開く既定にする
# - gvfs: ゴミ箱など / tumbler: サムネイル / xfconf: Thunar の設定の保存
# - 差し込んだディスクの自動マウント (thunar-volman) は入れない。VM に渡す Windows のディスクは
#   physical-windows-vm.nix の udev ルールで udisks から隠してある
{ config, lib, pkgs, ... }:

{
  options.services.fileManager.enable = lib.mkEnableOption "Thunar as the default file manager";

  config = lib.mkIf config.services.fileManager.enable {
    programs.thunar = {
      enable = true;
      plugins = [ pkgs.thunar-archive-plugin ];
    };
    programs.xfconf.enable = true;
    services.gvfs.enable = true;
    services.tumbler.enable = true;
    environment.systemPackages = [ pkgs.file-roller ]; # 右クリックの圧縮・展開

    xdg.mime.defaultApplications = {
      "inode/directory" = "thunar.desktop";
      "x-scheme-handler/trash" = "thunar.desktop";
    };
  };
}
