# Tiling Window Manager Desktop Module
{ config, pkgs, lib, ... }:

with lib;

let
  cfg = config.services.desktopWM;

  # DPI からスケール値を計算
  # 96 dpi = 1x, 192 dpi = 2x
  scaleFactor = cfg.dpi / 96.0;
  cursorSize = builtins.floor (24 * scaleFactor);
  # GTK の整数スケール（2x 以上の整数倍のときのみ 2、それ以外は 1）
  gdkScale = if cfg.dpi >= 192 && lib.mod cfg.dpi 96 == 0 then cfg.dpi / 96 else 1;

in {
  options.services.desktopWM = {
    enable = mkEnableOption "Tiling WM desktop environment (i3, awesome, qtile)";

    defaultWM = mkOption {
      type = types.enum [ "awesome" "i3" "qtile" ];
      default = "awesome";
      description = "Default window manager for login session and XRDP";
    };

    # 値はマシン固有なので local.nix で指定する。
    # 今はマシンごとに 1 つの固定値 (X の Xft.dpi は画面全体で 1 つ) で、次のことは扱っていない。
    # 必要になったら対応するかもしれない:
    #   - モニタごとに違う DPI
    #   - 外部モニタをつないだときの DPI の自動切り替え
    #   - XRDP で入ったときの DPI の切り替え (接続元の画面に合わせる)
    dpi = mkOption {
      type = types.int;
      default = 96;
      description = "Display DPI for Xft and cursor scaling (96 = standard, 192 = 2x HiDPI)";
    };
  };

  config = mkIf cfg.enable {
    services.xserver = {
      enable = true;
      # DE を使わない WM セッションでも ~/.config/autostart/*.desktop を起動する
      # (systemd の xdg-autostart-generator 経由)
      desktopManager.runXdgAutostartIfNone = true;
      windowManager = {
        i3 = {
          enable = true;
          # 設定は dotfiles の i3/config (qtile から移植)。
          # i3blocks: バーのステータス / snixembed: SNI のトレイアイコンを i3bar (XEmbed) に出す /
          # wmname: Java アプリ対策 / jq: スクリプトで i3-msg の JSON を読む
          extraPackages = with pkgs; [ dmenu i3status i3lock i3blocks snixembed wmname jq ];
        };
        awesome.enable = true;
        qtile = {
          enable = true;
          extraPackages = python3Packages: with python3Packages; [
            pyxdg          # StatusNotifierのアイコン検索に必須
            qtile-extras
          ];
        };
      };

      # DPI 設定: Xresources を sessionCommands で設定
      displayManager.sessionCommands = ''
        ${pkgs.xrdb}/bin/xrdb -merge <<EOF
        Xft.dpi: ${toString cfg.dpi}
        Xft.autohint: 0
        Xft.lcdfilter: lcddefault
        Xft.hintstyle: hintfull
        Xft.hinting: 1
        Xft.antialias: 1
        Xft.rgba: rgb
        Xcursor.size: ${toString cursorSize}
        EOF

        # XDG autostart のアプリは systemd のユーザーサービスとして起動するので、/etc/profile の
        # 環境変数を受け継がない。IM モジュールの変数を渡さないと Discord などで fcitx5 が使えない
        for v in XMODIFIERS GTK_IM_MODULE QT_IM_MODULE SDL_IM_MODULE GLFW_IM_MODULE; do
          [ -n "''${!v-}" ] && /run/current-system/systemd/bin/systemctl --user import-environment "$v"
        done

        # runXdgAutostartIfNone は "none" デスクトップマネージャー (none+i3 / none+awesome) の
        # start でしか XDG autostart のターゲットを起動しない。qtile は sessionPackages の
        # 独立したセッション ("qtile") なのでそこを通らず、autostart が走らない。ここで起動する
        case "$DESKTOP_SESSION" in
          qtile)
            /run/current-system/systemd/bin/systemctl --user start xdg-autostart-if-no-desktop-manager.target || true
            ;;
        esac
      '';

      # Configure keymap in X11
      xkb = {
        variant = "";
        layout = "us";
        # Ctrl/CapsLock の入れ替えは keyd (configuration.nix) で内蔵キーボードのみに行う。
        # XKB で入れ替えると keyd が出力する Ctrl まで CapsLock に化けるため。
        options = "grp:alt_space_toggle";
      };
    };

    # セッション名: i3/awesome は "none+xxx"、qtile は "qtile"
    services.displayManager.defaultSession =
      if cfg.defaultWM == "qtile" then "qtile"
      else "none+${cfg.defaultWM}";
    services.xserver.displayManager.lightdm.enable = true;

    # Secret Service (org.freedesktop.secrets) を提供する keyring。
    # gh などがトークンを keyring に保存するため、WM セッションでも必要。
    # LightDM ログイン時のパスワードで login keyring を自動アンロックする。
    services.gnome.gnome-keyring.enable = true;
    security.pam.services.lightdm.enableGnomeKeyring = true;

    programs.nm-applet.enable = true;
    # backlight control
    # light は nixpkgs から削除されたため brightnessctl に移行。
    # udev ルールで video グループのユーザーが sudo なしで輝度を変更できる。
    # (brightnessctl 本体は下の「WM用パッケージ」に含めている)
    services.udev.packages = [ pkgs.brightnessctl ];

    # タッチパッド設定
    services.libinput = {
      enable = true;
      touchpad = {
        naturalScrolling = true;
        accelSpeed = "0.5";
        tappingDragLock = true;
      };
    };

    # XRDP設定
    services.xrdp.enable = true;
    services.xrdp.openFirewall = true;
    services.xrdp.defaultWindowManager = cfg.defaultWM;

    # ノートPCの蓋を閉じたときの動作
    services.logind.settings.Login = {
      HandleLidSwitch = "suspend";              # バッテリー駆動時: サスペンド
      HandleLidSwitchExternalPower = "suspend"; # 外部電源接続時: サスペンド
      HandleLidSwitchDocked = "ignore";         # ドッキングステーション接続時: 何もしない
    };

    # HiDPI: 環境変数
    environment.sessionVariables = {
      # GTK スケーリング
      # GDK_SCALE は整数しか取れないため、2x 以上の整数倍のときだけ UI を拡大し、
      # GDK_DPI_SCALE で Xft.dpi による文字拡大を打ち消す。
      # 1.5x などの非整数倍では GDK_SCALE=1 のまま Xft.dpi で文字だけ拡大する。
      GDK_SCALE = toString gdkScale;
      GDK_DPI_SCALE = toString (1.0 / gdkScale);
      # Qt スケーリング
      # Qt は Xft.dpi からスケールを自動算出する。QT_SCALE_FACTOR を併用すると
      # 二重に掛かる（144dpi で 1.5 × 1.5 = 2.25 倍）ので設定しない。
      QT_AUTO_SCREEN_SCALE_FACTOR = "1";            # Qt5
      QT_ENABLE_HIGHDPI_SCALING = "1";              # Qt5.14+ の新名称
      QT_SCALE_FACTOR_ROUNDING_POLICY = "PassThrough"; # 1.5 を 1 や 2 に丸めない（Qt6 は既定）
    };

    # WM用パッケージ
    environment.systemPackages = with pkgs; [
      # for i3
      feh
      dunst
      # for awesome
      bc
      acpi
      rofi
      pavucontrol
      pamixer
      brightnessctl

      flameshot  # スクリーンショット (qtile: mod+shift+s / Print)
      warpd      # キーボードでマウスポインタ操作 (qtile: mod+;)

      networkmanagerapplet
    ];

    # Picom コンポジター
    # 設定は window rules（libconfig のリスト "( ... )"）で書く。NixOS モジュールの
    # settings はリストを配列 "[ ... ]" にしか出力できず rules を書けないので、
    # 設定ファイルを直接作って ExecStart を差し替える（サービス定義はモジュールのまま）。
    # Wine の不可視ウィンドウ (SetLayeredWindowAttributes でアルファ 0) は
    # _NET_WM_WINDOW_OPACITY = 0 になるだけなので、コンポジターなしだと見えてしまう
    # (例: SSP でゴーストを最小化→復帰するとゴースト名の空ウィンドウが出る)
    services.picom.enable = true;
    systemd.user.services.picom.serviceConfig.ExecStart = mkForce
      "${getExe config.services.picom.package} --config ${pkgs.writeText "picom.conf" ''
        backend = "glx";
        vsync = true;
        fading = false;

        shadow = true;
        shadow-opacity = 0.5;
        shadow-offset-x = -7;
        shadow-offset-y = -7;

        # 角丸なし
        corner-radius = 0;

        blur-method = "dual_kawase";
        blur-size = 10;

        # 後のルールほど優先される
        rules = (
          # タスクバー（dock）のみ透明化・ブラー、影なし
          { match = "window_type != 'dock'"; blur-background = false; },
          { match = "window_type = 'dock'"; opacity = 0.85; shadow = false; },
          { match = "name = 'Notification' || class_g = 'Conky' || window_type = 'desktop'"; shadow = false; },
          # qtile のタイトルバー（dotfiles: qtile/titlebars.py）の影がその下のクライアントに落ちないようにする
          # (_QTILE_* の 2 つは qtile のときだけ使われる。i3 はタイトルバーを枠の一部として描く)
          { match = "_QTILE_TITLEBAR = 1"; clip-shadow-above = true; },
          # 装飾なしのフローティングウィンドウ（例: Wine で動かす SSP のゴースト）は
          # qtile が枠を外して _QTILE_FRAMELESS = 1 を立てる（dotfiles: qtile/titlebars.py）ので影も消す
          { match = "_QTILE_FRAMELESS = 1"; shadow = false; },
          # Wine はウィンドウマネージャー管理外 (~/.wine の X11 Driver Managed=N) なので
          # WM の目印が付かない。SSP（伺か）のゴースト・バルーンは形を切り抜いた
          # ウィンドウなので影を消す
          { match = "class_g = 'ssp.exe'"; shadow = false; }
        );
      ''}";

    # Home Manager: カーソルと GTK 設定（dpi 連動）
    home-manager.users.applepie = {
      # picom パッケージ同梱の /etc/xdg/autostart/picom.desktop を無効化する。
      # runXdgAutostartIfNone で WM セッションでも XDG autostart が走るため、これが
      # 上の systemd サービスより先に素の `picom` (~/.config/picom.conf) を起動し、
      # サービス側が "Another composite manager is already running" で再起動を繰り返していた
      xdg.configFile."autostart/picom.desktop".text = ''
        [Desktop Entry]
        Type=Application
        Name=picom
        Hidden=true
      '';

      home.pointerCursor = {
        enable = true;
        name = "BreezeX-Light";
        package = pkgs.callPackage ../../pkgs/breeze-cursor-theme.nix {};
        size = cursorSize;
        gtk.enable = true;
        x11.enable = false;  # ~/.Xresources は dotfiles で管理（衝突回避）
      };

      gtk = {
        enable = true;
        gtk2.force = true;  # KDE がシンボリックリンクを実ファイルに変換する問題を回避
        gtk3.extraConfig = {
          gtk-cursor-theme-size = cursorSize;
        };
      };
    };
  };
}
