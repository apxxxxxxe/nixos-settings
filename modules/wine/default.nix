# Wine（伺か / SSP 用）
# - wine と winetricks を入れる
# - Wine 環境 (~/.wine) の X11 Driver の Managed を N にする: Wine のウィンドウを
#   ウィンドウマネージャーの管理外 (override-redirect) にし、表示・最小化を Wine 自身に任せる。
#   qtile に管理させると、SSP のアイコン化・復帰のたびに Wine と qtile の最小化状態の
#   同期が競合し、すぐ解除されたりレイアウトが崩れたりする。管理外のウィンドウに
#   フォーカスを奪われたときのフォーカスの戻しは dotfiles の qtile/foreign_focus.py で行う (i3 で同じ対処が要るかは未確認)。
#   virtualDesktop が有効なあいだは、ウィンドウはすべて仮想デスクトップの中なのでこの設定は効かない
# - virtualDesktop: ~/.wine 全体を Wine の仮想デスクトップ (1 枚の X ウィンドウ、タイトル
#   "<name> - Wine デスクトップ") の中で動かす。SSP はゴーストごとにウィンドウを作るが、
#   niri では xwayland-satellite が管理外のウィンドウを扱いきれず (一部がタイトルバー付きの
#   floating ウィンドウになるなど)、タイル型の WM では 1 枚にまとめたほうが楽。
#   仮想デスクトップの中では重なり順・フォーカス・タスクバー (EnableShell。SSP をアイコン化した
#   ときのトレイ) を Wine が受け持ち、クリップボードと XIM は外の X のまま使える。
#   解像度は固定で、ウィンドウの大きさには追従しない (Wine は仮想デスクトップの解像度を
#   決まった標準解像度の一覧と初期値からしか選べない)。niri の window-rule (dotfiles の config.kdl) で
#   列幅をデスクトップの幅に固定し、高さはメインのモニターのタイルの高さに合わせて size に入れておく。
#   Xephyr (入れ子の X サーバー) の中で動かす方式も試したが、中に WM が無いので重なり順が崩れて
#   トレイの窓が隠れ、クリップボードや IME の中継も要って複雑なのでやめた。
#   SSP の燭台などの半透明アニメーションのちらつきは、niri で直接動かしても picom で合成しても
#   出るので、方式とは関係ない (下の x11Shim で直す)
# - x11Shim: winex11 (Wine の X11 ドライバ) の表示の乱れを LD_PRELOAD (x11shim.c) で直す。
#   (1) ちらつき: winex11 は MIT-SHM のイメージのメモリをそのままウィンドウの描画先 (DIB) に使い、
#   XShmPutImage のあと X サーバーが読み終えるのを待たない。毎フレーム UpdateLayeredWindow で
#   描き直すアプリ (SSP: 黒で塗ってから新しいフレームを合成) は、サーバーが前のフレームを
#   コピーしている最中に共有メモリを書き換えるので、描きかけ (下半分が黒など) のフレームが
#   画面に出てちらつく。XShmPutImage のたびに XSync で待つ LD_PRELOAD (x11shim.c) を
#   wine コマンドのラッパーで入れる。Wine にパッチを当てるとバイナリキャッシュが効かず
#   毎回ソースからビルドになるので LD_PRELOAD にした。
#   (2) ポーズが変わったときの残像: 仮想デスクトップのウィンドウは背景色なしで作られるので、上の
#   ウィンドウの形 (XShape) が縮んで空いた所に、explorer.exe が Expose を受けて塗り直すまで
#   前の絵が残る (最大 160ms ほど)。作成時に virtualDesktop.background の色を背景色に設定し、
#   X サーバーにその場で塗らせる (色は環境変数 WINE_DESKTOP_BACKGROUND で渡す)。
#   LD_PRELOAD にはファイル名だけを書き、32bit / 64bit 版の置き場所を LD_LIBRARY_PATH に
#   並べる (ld.so はアーキテクチャの合わない方を黙って飛ばす)
#
# レジストリは Wine 環境の中のファイルなので、Home Manager のアクティベーション
# (nixos-rebuild switch のたび) で値を確かめ、違っていれば wine reg add で直す。
# Wine 環境がまだ無いときは何もしない（作ったあとの次の switch で設定される）。
# オプションを false にしても値は消さない（戻すときは wine reg delete で消す）
{ config, lib, pkgs, ... }:

let
  inherit (lib) mkEnableOption mkOption mkIf types optionalString;
  cfg = config.programs.wineSetup;
  vd = cfg.virtualDesktop;

  x11ShimLib = stdenv: stdenv.mkDerivation {
    pname = "wine-x11shim";
    version = "1";
    src = ./x11shim.c;
    dontUnpack = true;
    buildPhase = ''
      $CC -shared -fPIC -O2 -Wall -o libwine-x11shim.so $src
    '';
    installPhase = ''
      install -Dm755 libwine-x11shim.so $out/lib/libwine-x11shim.so
    '';
  };
  x11Shim64 = x11ShimLib pkgs.stdenv;
  x11Shim32 = x11ShimLib pkgs.pkgsi686Linux.stdenv;

  # wine を LD_PRELOAD 付きで起動するラッパー (wineserver などほかのコマンドはそのまま)
  wine =
    if cfg.x11Shim then
      pkgs.symlinkJoin {
        name = "${pkgs.wine.name}-x11shim";
        paths = [ pkgs.wine ];
        nativeBuildInputs = [ pkgs.makeWrapper ];
        postBuild = ''
          wrapProgram $out/bin/wine \
            --prefix LD_LIBRARY_PATH : ${x11Shim32}/lib:${x11Shim64}/lib \
            --prefix LD_PRELOAD " " libwine-x11shim.so${optionalString vd.enable " --set WINE_DESKTOP_BACKGROUND \"${vd.background}\""}
        '';
      }
    else pkgs.wine;
in
{
  options.programs.wineSetup = {
    enable = mkEnableOption "Wine with an unmanaged-window registry default";

    user = mkOption {
      type = types.str;
      default = "applepie";
      description = "Wine 環境 (~/.wine) を持つユーザー";
    };

    unmanagedWindows = mkOption {
      type = types.bool;
      default = true;
      description = ''
        ~/.wine の HKCU\Software\Wine\X11 Driver に Managed=N を設定する
      '';
    };

    x11Shim = mkOption {
      type = types.bool;
      default = true;
      description = ''
        wine コマンドを、XShmPutImage のたびに X サーバーの読み終わりを待ち、
        仮想デスクトップに背景色を付ける LD_PRELOAD (x11shim.c) 付きで起動する
        (SSP のアニメーションのちらつきと、ポーズが変わったときの残像の対策)
      '';
    };

    virtualDesktop = {
      enable = mkOption {
        type = types.bool;
        default = true;
        description = ''
          ~/.wine 全体を Wine の仮想デスクトップの中で動かす
          (HKCU\Software\Wine\Explorer の Desktop と Explorer\Desktops)
        '';
      };

      name = mkOption {
        type = types.strMatching "[A-Za-z0-9_-]+";
        default = "SSP";
        description = ''
          仮想デスクトップの名前。ウィンドウのタイトルは "<name> - Wine デスクトップ" になる
        '';
      };

      size = mkOption {
        type = types.strMatching "[0-9]+x[0-9]+";
        default = "1256x1347";
        description = ''
          仮想デスクトップの解像度 (固定)。WM が与えるウィンドウの中身の大きさに合わせる。
          既定値は 2560x1440 のモニターで niri の半分幅の列 (1256x1372、うち上の 25px は
          タイトルバー) に合わせたもの
        '';
      };

      background = mkOption {
        type = types.strMatching "[0-9]+ [0-9]+ [0-9]+";
        default = "48 48 48";
        description = ''
          仮想デスクトップの背景色 ("R G B"。HKCU\Control Panel\Colors の Background)。
          ゴーストの透過部分の下に見える。次に仮想デスクトップを開いたときから効く
        '';
      };

      enableShell = mkOption {
        type = types.bool;
        default = true;
        description = ''
          仮想デスクトップの下端にタスクバーを出す (SSP をアイコン化したときのトレイアイコンもここに出る)
        '';
      };
    };
  };

  config = mkIf cfg.enable {
    environment.systemPackages = [ wine pkgs.winetricks ];

    home-manager.users.${cfg.user} = { lib, ... }: {
      home.activation.wineRegistry = lib.hm.dag.entryAfter [ "writeBoundary" ] (''
        wine_reg="$HOME/.wine/user.reg"
        # user.reg の [セクション] に行があるか ($1: セクション名, $2: 行)。セクション名の \ は \\ で書く
        wine_reg_has() {
          SECTION="[$1]" LINE="$2" ${pkgs.gawk}/bin/awk '
              index($0, ENVIRON["SECTION"]) == 1 { in_section = 1; next }
              /^\[/ { in_section = 0 }
              in_section && $0 == ENVIRON["LINE"] { found = 1 }
              END { exit !found }
            ' "$wine_reg"
        }
        # $1: キー, $2: 名前, $3: 値, $4: 型 (省略時 REG_SZ)。
        # 起動中の wineserver があればそこに書く。wineserver -w は SSP などが
        # 動いていると終了を待ち続けるので使わない
        wine_reg_add() {
          verboseEcho "Setting Wine registry $1\\$2=$3 in $HOME/.wine"
          run env WINEPREFIX="$HOME/.wine" WINEDEBUG=-all \
            ${pkgs.wine}/bin/wine reg add "$1" /v "$2" /t "''${4:-REG_SZ}" /d "$3" /f >/dev/null
        }
        if [ -f "$wine_reg" ]; then
      '' + optionalString cfg.unmanagedWindows ''
          wine_reg_has 'Software\\Wine\\X11 Driver' '"Managed"="N"' \
            || wine_reg_add 'HKCU\Software\Wine\X11 Driver' Managed N
      '' + optionalString vd.enable ''
          wine_reg_has 'Software\\Wine\\Explorer' '"Desktop"="${vd.name}"' \
            || wine_reg_add 'HKCU\Software\Wine\Explorer' Desktop ${vd.name}
          wine_reg_has 'Software\\Wine\\Explorer\\Desktops' '"${vd.name}"="${vd.size}"' \
            || wine_reg_add 'HKCU\Software\Wine\Explorer\Desktops' ${vd.name} ${vd.size}
          # Wine (win32u) は仮想デスクトップの初期解像度を名前によらず Desktops の Default から読み、
          # 標準解像度の一覧に無い大きさはそこに無いと選べないので、同じ値を入れておく
          wine_reg_has 'Software\\Wine\\Explorer\\Desktops' '"Default"="${vd.size}"' \
            || wine_reg_add 'HKCU\Software\Wine\Explorer\Desktops' Default ${vd.size}
          wine_reg_has 'Software\\Wine\\Explorer\\Desktops\\${vd.name}' '"EnableShell"=dword:0000000${if vd.enableShell then "1" else "0"}' \
            || wine_reg_add 'HKCU\Software\Wine\Explorer\Desktops\${vd.name}' EnableShell ${if vd.enableShell then "1" else "0"} REG_DWORD
          wine_reg_has 'Control Panel\\Colors' '"Background"="${vd.background}"' \
            || wine_reg_add 'HKCU\Control Panel\Colors' Background '${vd.background}'
      '' + ''
        fi
      '');
    };
  };
}
