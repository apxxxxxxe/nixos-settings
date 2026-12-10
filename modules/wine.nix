# Wine（伺か / SSP 用）
# - wine と winetricks を入れる
# - Wine 環境 (~/.wine) の X11 Driver の Managed を N にする: Wine のウィンドウを
#   ウィンドウマネージャーの管理外 (override-redirect) にし、表示・最小化を Wine 自身に任せる。
#   qtile に管理させると、SSP のアイコン化・復帰のたびに Wine と qtile の最小化状態の
#   同期が競合し、すぐ解除されたりレイアウトが崩れたりする。管理外のウィンドウに
#   フォーカスを奪われたときのフォーカスの戻しは dotfiles の qtile/foreign_focus.py で行う (i3 で同じ対処が要るかは未確認)
#
# レジストリは Wine 環境の中のファイルなので、Home Manager のアクティベーション
# (nixos-rebuild switch のたび) で値を確かめ、違っていれば wine reg add で直す。
# Wine 環境がまだ無いときは何もしない（作ったあとの次の switch で設定される）
{ config, lib, pkgs, ... }:

let
  inherit (lib) mkEnableOption mkOption mkIf types;
  cfg = config.programs.wineSetup;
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
        ~/.wine の HKCU\Software\Wine\X11 Driver に Managed=N を設定する。
        false にしても値は消さない（戻すときは wine reg delete で消す）
      '';
    };
  };

  config = mkIf cfg.enable {
    environment.systemPackages = [ pkgs.wine pkgs.winetricks ];

    home-manager.users.${cfg.user} = { lib, ... }: {
      home.activation.wineUnmanagedWindows = mkIf cfg.unmanagedWindows
        (lib.hm.dag.entryAfter [ "writeBoundary" ] ''
          wine_reg="$HOME/.wine/user.reg"
          if [ -f "$wine_reg" ]; then
            # [Software\\Wine\\X11 Driver] セクションに "Managed"="N" があるか
            if ! ${pkgs.gawk}/bin/awk '
                index($0, "[Software\\\\Wine\\\\X11 Driver]") == 1 { in_section = 1; next }
                /^\[/ { in_section = 0 }
                in_section && $0 == "\"Managed\"=\"N\"" { found = 1 }
                END { exit !found }
              ' "$wine_reg"; then
              verboseEcho "Setting Wine X11 Driver Managed=N in $HOME/.wine"
              # 起動中の wineserver があればそこに書く。wineserver -w は SSP などが
              # 動いていると終了を待ち続けるので使わない
              run env WINEPREFIX="$HOME/.wine" WINEDEBUG=-all \
                ${pkgs.wine}/bin/wine reg add 'HKCU\Software\Wine\X11 Driver' \
                /v Managed /t REG_SZ /d N /f >/dev/null
            fi
          fi
        '');
    };
  };
}
