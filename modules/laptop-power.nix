# ノート PC 向け省電力設定
# 有効化はマシン固有の local.nix で行う:
#   services.laptopPower.enable = true;
{ config, lib, pkgs, ... }:
let
  cfg = config.services.laptopPower;
in
{
  options.services.laptopPower = {
    enable = lib.mkEnableOption "laptop power saving (TLP, thermald, upower)";

    intelGraphics = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Intel 内蔵 GPU 向けの VA-API ドライバ (intel-media-driver) を入れて動画をハードウェアデコードする";
    };

    intelCpu = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Intel CPU 向けの温度管理デーモン thermald を有効にする";
    };
  };

  config = lib.mkIf cfg.enable {
    # AC / バッテリーで電源設定を自動切り替え
    services.tlp = {
      enable = true;
      settings = {
        CPU_ENERGY_PERF_POLICY_ON_AC = "balance_performance";
        CPU_ENERGY_PERF_POLICY_ON_BAT = "power";
        CPU_BOOST_ON_AC = 1;
        CPU_BOOST_ON_BAT = 0;
        PLATFORM_PROFILE_ON_AC = "balanced";
        PLATFORM_PROFILE_ON_BAT = "low-power";
        PCIE_ASPM_ON_AC = "default";
        PCIE_ASPM_ON_BAT = "powersupersave";
        RUNTIME_PM_ON_AC = "on";
        RUNTIME_PM_ON_BAT = "auto";
        WIFI_PWR_ON_AC = "off";
        WIFI_PWR_ON_BAT = "on";
        # USB オートサスペンドから Bluetooth・スマホを除外 (入力機器は TLP が既定で除外)
        USB_EXCLUDE_BTUSB = 1;
        USB_EXCLUDE_PHONE = 1;
        # バッテリー時、接続中の機器がない Bluetooth は自動でオフにする
        DEVICES_TO_DISABLE_ON_BAT_NOT_IN_USE = "bluetooth";
      };
    };

    # TLP と power-profiles-daemon は競合する (GNOME / KDE モジュールが自動で有効化する)
    services.power-profiles-daemon.enable = lib.mkForce false;

    services.thermald.enable = cfg.intelCpu;

    # バッテリー残量の取得・低残量時の動作
    services.upower.enable = true;

    # 動画のハードウェアデコード (Firefox などの VA-API)
    hardware.graphics = lib.mkIf cfg.intelGraphics {
      enable = true;
      extraPackages = [ pkgs.intel-media-driver ];
    };
    environment.sessionVariables = lib.mkIf cfg.intelGraphics {
      LIBVA_DRIVER_NAME = "iHD";
    };

    # 消費電力の確認用 (sudo powertop)
    environment.systemPackages = [ pkgs.powertop ];
  };
}
