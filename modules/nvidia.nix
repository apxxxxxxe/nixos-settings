# NVIDIA GPU をプロプライエタリドライバ (カーネルモジュールはオープン版) で使う。nouveau は無効になる
# 有効化はマシン固有の local.nix で行う:
#   hardware.nvidiaGpu.enable = true;
# モニタが NVIDIA 側に繋がっている前提 (PRIME は使わない)。iGPU 側の出力は X から使えなくなる
{ config, lib, ... }:
let
  cfg = config.hardware.nvidiaGpu;
in
{
  options.hardware.nvidiaGpu = {
    enable = lib.mkEnableOption "NVIDIA proprietary driver (replaces nouveau)";

    open = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        オープンソース版のカーネルモジュールを使う。Turing (RTX 20xx / GTX 16xx) 以降で推奨。
        それより古い GPU では false にする
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    # X (LightDM / WM) が nvidia ドライバを使う。これで nouveau もブラックリストされる
    services.xserver.videoDrivers = [ "nvidia" ];

    hardware.graphics.enable = true;

    hardware.nvidia = {
      open = cfg.open;
      # KMS (nvidia-drm.modeset=1): ティアリング対策・Wayland・コンソールの解像度に必要
      modesetting.enable = true;
      # サスペンド時に VRAM を退避する (復帰後に画面が壊れるのを防ぐ)
      powerManagement.enable = true;
      nvidiaSettings = true;
      # Firefox などの動画ハードウェアデコード (nvidia-vaapi-driver)
      videoAcceleration = true;
    };
  };
}
