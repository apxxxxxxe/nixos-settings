# 指定した USB Bluetooth アダプタを Linux から使わないようにする
#
# Windows とのデュアルブートで同じ機器 (イヤホンなど) を両方の OS でペアリングすると、
# 同じアダプタ (同じ MAC) だと機器側のリンクキーが後勝ちで上書きされ、片方でしか繋がらない。
# OS ごとに別のアダプタを使えば機器からは別の PC に見えるので、鍵を共有しなくて済む。
# ここで指定したアダプタは Windows 専用とし、Linux では USB デバイスごと無効化する
# (udev で authorized=0 にするので btusb が載らず、bluetoothd にも見えない)。
#
# 値は local.nix で指定する。例:
#   hardware.bluetoothAdapters.disabledUsb = [ "0e8d:0616" ];  # "<idVendor>:<idProduct>"
# ID は /sys/class/bluetooth/hci*/device/../idVendor, idProduct で確認できる
{ config, lib, ... }:

let
  cfg = config.hardware.bluetoothAdapters;

  rule = id:
    let
      parts = lib.splitString ":" id;
      vendor = builtins.elemAt parts 0;
      product = builtins.elemAt parts 1;
    in
    ''ACTION=="add", SUBSYSTEM=="usb", ENV{DEVTYPE}=="usb_device", ATTR{idVendor}=="${vendor}", ATTR{idProduct}=="${product}", ATTR{authorized}="0"'';
in
{
  options.hardware.bluetoothAdapters.disabledUsb = lib.mkOption {
    type = lib.types.listOf (lib.types.strMatching "[0-9a-f]{4}:[0-9a-f]{4}");
    default = [ ];
    example = [ "0e8d:0616" ];
    description = ''
      Linux で使わない USB Bluetooth アダプタ ("idVendor:idProduct", 小文字 16 進)。
      デュアルブートで Windows 専用にするアダプタを指定する。
    '';
  };

  config = lib.mkIf (cfg.disabledUsb != [ ]) {
    services.udev.extraRules = lib.concatMapStringsSep "\n" rule cfg.disabledUsb + "\n";
  };
}
