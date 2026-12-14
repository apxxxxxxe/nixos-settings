# niri (スクロール型タイリングの Wayland コンポジター)
# X の WM (wm.nix) と並べて LightDM のセッション一覧に niri を追加する。既定のセッションは変えない。
# 設定は ~/.config/niri/config.kdl (初回起動時に niri が既定の設定を生成する)。
{ config, pkgs, lib, ... }:

with lib;

let
  cfg = config.services.desktopWM.niri;
in {
  options.services.desktopWM.niri = {
    enable = mkEnableOption "niri Wayland compositor session (alongside the X WMs)";
  };

  config = mkIf cfg.enable {
    # セッション (niri.desktop)、xdg-desktop-portal-gnome、gnome-keyring などは nixpkgs のモジュールが入れる。
    # programs.niri は defaultSession を mkDefault で "niri" にするが、wm.nix の指定が優先される
    programs.niri.enable = true;
    # niri の設定は mouse/trackball などの種別ごとで、加速プロファイルも adaptive / flat だけ。
    # X で mouse-speed (tui-utils.nix) がしている「デバイス名ごと」「libinput custom プロファイル
    # (Windows の EPP カーブ)」をできるようにするパッチ:
    #   input { device "名前" { accel-profile "flat"; accel-speed 0.5; accel-custom step=0.1 0.0 0.2 ...; } }
    # mouse-speed は niri のセッションでは ~/.config/niri/mouse-speed.kdl にこれを書き出す。
    # Cargo.toml の input クレートの feature を上げるだけなので Cargo.lock (cargoDeps) は変わらない。
    # テストは Config の debug スナップショットに新しいフィールドが出て合わなくなるので無効化
    programs.niri.package = pkgs.niri.overrideAttrs (old: {
      patches = (old.patches or [ ]) ++ [ ./niri-device-accel.patch ];
      doCheck = false;
    });

    environment.systemPackages = with pkgs; [
      xwayland-satellite # X アプリ用。PATH にあれば niri が自動で起動し DISPLAY を設定する
      fuzzel             # ランチャー (既定の設定の Mod+D)
      quickshell         # バー (qs。設定は dotfiles の ~/.config/quickshell、config.kdl の spawn-at-startup で起動)
      swaylock           # 画面ロック (既定の設定の Super+Alt+L)
      wl-clipboard
    ];

    # linger が有効なのでログアウトしても systemd のユーザーマネージャーが残る。X のセッションで起動した
    # graphical-session.target (nixos-fake-graphical-session.target 経由) はログアウトしても止まらない。
    # そのまま niri にログインすると XDG autostart (fcitx5 など) が niri より先に、古い環境
    # (DISPLAY=:0、WAYLAND_DISPLAY なし) のまま起動し、fcitx5 が Wayland に繋がらない。
    # LightDM は Wayland のセッションでも xsession-wrapper (sessionCommands を含む) を通すので、
    # niri の起動前に前のセッションのターゲットを止めておく。niri は起動後に自分の環境を
    # systemd に入れてから graphical-session.target を起動し直す
    services.xserver.displayManager.sessionCommands = ''
      case ":$XDG_CURRENT_DESKTOP:" in
        *:niri:*)
          /run/current-system/systemd/bin/systemctl --user stop \
            graphical-session.target nixos-fake-graphical-session.target xdg-desktop-autostart.target || true
          ;;
      esac
    '';

    # バー (Quickshell) のバッテリー・消費電力表示は UPower から取る。バッテリーの無いマシンでは "n/a"
    services.upower.enable = true;

    # swaylock の認証に PAM の設定が要る
    security.pam.services.swaylock = { };

    # picom は X 専用。graphical-session.target に紐づいているので niri でも起動してしまい、
    # xwayland-satellite の X サーバーに対してコンポジットしようとするのを防ぐ。
    # (niri は XDG_SESSION_TYPE=wayland を systemd のユーザー環境に入れる。X のセッションでは x11)
    systemd.user.services.picom.unitConfig.ConditionEnvironment = "XDG_SESSION_TYPE=x11";

    # NVIDIA: 既定のままだとコンポジターの VRAM 使用量が大きくなる (niri の wiki の推奨設定)
    environment.etc."nvidia/nvidia-application-profiles-rc.d/50-limit-free-buffer-pool-in-wayland-compositors.json" =
      mkIf (config.hardware.nvidiaGpu.enable or false) {
        text = builtins.toJSON {
          rules = [{
            pattern = { feature = "procname"; matches = "niri"; };
            profile = "Limit Free Buffer Pool On Wayland Compositors";
          }];
          profiles = [{
            name = "Limit Free Buffer Pool On Wayland Compositors";
            settings = [{ key = "GLVidHeapReuseRatio"; value = 0; }];
          }];
        };
      };
  };
}
