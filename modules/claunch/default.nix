# CLaunch 風の選択式ランチャーとクイック設定パネル (GTK3, X11 用)
#
#   claunch          ランチャーを出す / 隠す (常駐していなければ起動する)
#   claunch panel    クイック設定パネルを出す / 隠す
#   claunch add <パスか URL>...  空いている所へ登録する (yazi では c l)
#   claunch daemon   常駐だけする (ログイン時に sessionCommands から起動)
#
# - 登録は ~/.config/claunch/items.json。頻繁に変えるので Nix では管理しない
# - mouseChord.device を指定すると「左を押しながら右クリック」でも開く。X11 では左を押した時点で
#   アプリがマウスを占有し、右を横取りできないので、evdev で受けて uinput の仮想マウスへ流し直す
#   (mouse-chord.c)。サービスが止まると占有が解けて、マウスは直接動く
# - モニタの輝度は DDC/CI (ddcutil)。モニタ側が対応している必要がある
{ config, lib, pkgs, ... }:

with lib;

let
  cfg = config.programs.claunch;

  py = pkgs.python3.withPackages (p: [ p.pygobject3 p.pycairo ]);
  typelibs = makeSearchPath "lib/girepository-1.0" (map (p: p.out or p) (with pkgs; [
    gtk3 pango gdk-pixbuf at-spi2-core harfbuzz glib gobject-introspection
  ]));
  src = pkgs.runCommand "claunch-src" { } ''
    mkdir -p $out
    cp ${./claunch.py} $out/claunch.py
    cp ${./panel.py} $out/panel.py
    ${pkgs.python3}/bin/python3 -m py_compile $out/*.py
    rm -rf $out/__pycache__
  '';
  # 起動したアプリに影響しないよう、ここで足す変数は claunch.py が子プロセスの環境から外す
  claunch = pkgs.writeShellScriptBin "claunch" ''
    export GI_TYPELIB_PATH=${typelibs}
    export GSETTINGS_SCHEMA_DIR=${pkgs.gtk3}/share/gsettings-schemas/${pkgs.gtk3.name}/glib-2.0/schemas
    export CLAUNCH_GIO=${pkgs.glib.bin}/bin/gio  # .desktop の起動用 (PATH には無い)
    exec ${py}/bin/python3 ${src}/claunch.py "$@"
  '';

  mouse-chord = pkgs.stdenv.mkDerivation {
    name = "mouse-chord";
    src = lib.fileset.toSource {
      root = ./.;
      fileset = lib.fileset.unions [ ./chord.h ./mouse-chord.c ./chord-test.c ];
    };
    nativeBuildInputs = [ pkgs.pkg-config ];
    buildInputs = [ pkgs.libevdev ];
    buildPhase = ''
      $CC -O2 -Wall -Wextra mouse-chord.c -o mouse-chord $(pkg-config --cflags --libs libevdev)
      $CC -Wall chord-test.c -o chord-test
    '';
    doCheck = true;
    checkPhase = "./chord-test";
    installPhase = "install -Dm755 mouse-chord $out/bin/mouse-chord";
  };
in {
  options.programs.claunch = {
    enable = mkEnableOption "CLaunch-like launcher and quick settings panel";

    user = mkOption {
      type = types.str;
      default = "applepie";
      description = "モニタの輝度を変えるために i2c グループへ入れるユーザー";
    };

    mouseChord = {
      device = mkOption {
        type = types.nullOr types.str;
        default = null;
        example = "/dev/input/by-id/usb-Logitech_USB_Receiver-if01-event-mouse";
        description = "左を押しながら右クリックでランチャーを開くマウス (マシン固有なので local.nix で指定)";
      };
      threshold = mkOption {
        type = types.int;
        default = 25;
        description = "左を押してからこれより動いていたら (ドラッグ中) 開かない。単位はマウスのカウント";
      };
    };
  };

  config = mkIf cfg.enable (mkMerge [
    {
      environment.systemPackages = [ claunch pkgs.ddcutil pkgs.libnotify ];
      # yazi で選んだファイルをランチャーへ登録する
      home-manager.users.${cfg.user}.programs.yazi.keymap.mgr.prepend_keymap = [
        { on = [ "c" "l" ]; run = "shell -- claunch add %s"; desc = "Add to claunch"; }
      ];
      hardware.i2c.enable = true;
      users.users.${cfg.user}.extraGroups = [ "i2c" ];
      services.xserver.displayManager.sessionCommands = ''
        ${claunch}/bin/claunch daemon &
      '';
    }
    (mkIf (cfg.mouseChord.device != null) {
      hardware.uinput.enable = true;
      systemd.services.mouse-chord = {
        description = "Left+right click chord for claunch";
        wantedBy = [ "multi-user.target" ];
        startLimitIntervalSec = 0;
        serviceConfig = {
          ExecStart = escapeShellArgs [
            "${mouse-chord}/bin/mouse-chord" cfg.mouseChord.device
            "/run/mouse-chord/socket" (toString cfg.mouseChord.threshold)
          ];
          Restart = "always";
          RestartSec = 1;
          DynamicUser = true;
          Group = "users"; # ソケット (0660) に一般ユーザーから繋げるように
          SupplementaryGroups = [ "input" "uinput" ];
          RuntimeDirectory = "mouse-chord";
          RuntimeDirectoryMode = "0750";
          CPUSchedulingPolicy = "rr";
          CPUSchedulingPriority = 10;
          PrivateNetwork = true;
          ProtectHome = true;
        };
      };
    })
  ]);
}
