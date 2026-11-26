# TUI ユーティリティ
# インストール済みアプリ一覧 / フォント一覧 / ファイルマネージャ / 設定メニューを
# ターミナル上で扱うためのツール群。GUI は TUI で代替できないもの (画面配置・GTK テーマ) だけ。
#
#   apps        デスクトップアプリ一覧 (Enter で起動)
#   apps -p     Nix でインストールしたパッケージ一覧 (Enter で nix-tree)
#   fonts       フォント一覧 + プレビュー (Enter でファミリー名をクリップボードへ)
#   yazi        ファイルマネージャ
#   settings    各種設定ツールのランチャー
{ config, lib, pkgs, ... }:

with lib;

let
  cfg = config.programs.tuiUtils;

  apps = pkgs.writeShellApplication {
    name = "apps";
    runtimeInputs = with pkgs; [ fzf gawk coreutils gtk3 nix-tree util-linux ];
    text = ''
      list_desktop() {
        local dirs d f
        local -a files=()
        shopt -s nullglob
        # 先に見つかったものが優先 (ユーザーの上書き・非表示指定を反映)
        IFS=: read -r -a dirs <<< "''${XDG_DATA_HOME:-$HOME/.local/share}:''${XDG_DATA_DIRS:-/run/current-system/sw/share}"
        for d in "''${dirs[@]}"; do
          for f in "$d"/applications/*.desktop; do files+=("$f"); done
        done
        [ "''${#files[@]}" -eq 0 ] && return
        awk '
          function flush() {
            if (file == "" || (id in seen)) return
            seen[id] = 1
            if (hide || type != "Application") return
            printf "%s\t%s\t%s\n", id, (jname != "" ? jname : name), (jcmt != "" ? jcmt : cmt)
          }
          FNR == 1 {
            flush()
            file = FILENAME; id = FILENAME; sub(/.*\//, "", id)
            sec = 0; name = ""; jname = ""; cmt = ""; jcmt = ""; hide = 0; type = ""
          }
          /^\[/ { sec = ($0 == "[Desktop Entry]"); next }
          !sec { next }
          /^Name=/        { name  = substr($0, 6) }
          /^Name\[ja\]=/  { jname = substr($0, 10) }
          /^Comment=/     { cmt   = substr($0, 9) }
          /^Comment\[ja\]=/ { jcmt = substr($0, 13) }
          /^(NoDisplay|Hidden)=true/ { hide = 1 }
          /^Type=/        { type  = substr($0, 6) }
          END { flush() }
        ' "''${files[@]}" | sort -t$'\t' -k2,2f
      }

      list_pkgs() {
        local profile
        for profile in /run/current-system/sw "/etc/profiles/per-user/$USER" "$HOME/.nix-profile"; do
          [ -e "$profile" ] || continue
          nix-store -q --references "$(readlink -f "$profile")" 2>/dev/null \
            | awk -v p="$profile" '/-(man|doc|devdoc|info)$/ { next } { n = $0; sub(/^\/nix\/store\/[a-z0-9]+-/, "", n); printf "%s\t%s\t%s\n", $0, n, p }'
        done | sort -t$'\t' -k2,2f -u
      }

      case "''${1:-}" in
        -p|--pkgs)
          sel=$(list_pkgs | fzf --delimiter='\t' --with-nth=2,3 --prompt='packages> ' \
            --preview='ls -1 {1}/bin 2>/dev/null || echo "(bin なし)"' \
            --header='Enter: nix-tree で依存関係を表示') || exit 0
          exec nix-tree "$(cut -f1 <<< "$sel")"
          ;;
        -h|--help)
          echo "usage: apps [-p|--pkgs]"
          ;;
        *)
          sel=$(list_desktop | fzf --delimiter='\t' --with-nth=2,3 --prompt='apps> ' \
            --header='Enter: 起動') || exit 0
          id=$(cut -f1 <<< "$sel")
          setsid -f gtk-launch "''${id%.desktop}" >/dev/null 2>&1
          ;;
      esac
    '';
  };

  fonts = pkgs.writeShellApplication {
    name = "fonts";
    runtimeInputs = with pkgs; [ fzf fontconfig imagemagick chafa coreutils gnused xclip ];
    text = ''
      # fontconfig パターンの特殊文字 (\ : -) をエスケープ
      escape() { local s=''${1//\\/\\\\}; s=''${s//:/\\:}; printf '%s' "''${s//-/\\-}"; }

      if [ "''${1:-}" = "--preview" ]; then
        fam=$2
        file=$(fc-match -f '%{file}' ":family=$(escape "$fam")")
        echo "$fam"
        echo "$file"
        echo
        magick -background white -fill black -font "$file" -pointsize 64 \
          label:"$(printf 'AaBbCc 0123 !?@&\nあいうえお 漢字 カタカナ\nThe quick brown fox')" png:- 2>/dev/null \
          | chafa -s "''${FZF_PREVIEW_COLUMNS:-80}x$(( ''${FZF_PREVIEW_LINES:-24} / 2 ))" - || echo "(プレビュー不可)"
        echo
        echo "Styles:"
        fc-list ":family=$(escape "$fam")" style | sed 's/^:style=/  /' | sort -u
        exit 0
      fi

      sel=$(fc-list --format '%{family[0]}\n' | sort -u \
        | fzf --prompt='fonts> ' --preview='fonts --preview {}' --preview-window=right,60% \
          --header='Enter: ファミリー名をクリップボードにコピー') || exit 0
      printf '%s' "$sel" | xclip -selection clipboard
      echo "$sel"
    '';
  };

  settings = pkgs.writeShellApplication {
    name = "settings";
    runtimeInputs = with pkgs; [ fzf coreutils util-linux ];
    text = ''
      # label <TAB> 種別 (tui/gui) <TAB> コマンド
      entries=$(cat <<'EOF'
      ネットワーク (Wi-Fi / 有線 / VPN)	tui	nmtui
      Bluetooth	tui	bluetui
      音量・入出力デバイス	tui	wiremix
      systemd サービス・ログ	tui	isd
      プロセス・リソース	tui	btop
      ディスク使用量	tui	ncdu ~
      ファイル	tui	yazi
      インストール済みアプリ	tui	apps
      インストール済みパッケージ	tui	apps -p
      フォント	tui	fonts
      NixOS 設定を編集	tui	cd /etc/nixos && ''${EDITOR:-nvim} configuration.nix
      [GUI] ディスプレイ配置	gui	arandr
      [GUI] GTK テーマ・アイコン・カーソル	gui	lxappearance
      [GUI] 入力メソッド (fcitx5)	gui	fcitx5-configtool
      EOF
      )
      sel=$(fzf --delimiter='\t' --with-nth=1 --prompt='settings> ' <<< "$entries") || exit 0
      kind=$(cut -f2 <<< "$sel")
      cmd=$(cut -f3 <<< "$sel")
      if [ "$kind" = gui ]; then
        setsid -f sh -c "$cmd" >/dev/null 2>&1
      else
        exec sh -c "$cmd"
      fi
    '';
  };

  # --- yazi の高速化 (特に SMB などネットワーク上のファイル) ---
  #
  # file(1) 5.4x は MIME 判定のためにファイル先頭を最大 7MiB 読む。yazi はディレクトリ内の
  # 全ファイルに対してこれを実行するため、ネットワーク上では画像をほぼ丸ごと転送してしまう。
  # 64KiB に制限しても MIME 判定 (先頭のマジックナンバー) には十分。
  fileLimited = pkgs.writeShellScript "file-limited" ''
    exec ${pkgs.file}/bin/file -P bytes=65536 "$@"
  '';
  yaziWrapped = pkgs.symlinkJoin {
    name = "yazi-wrapped";
    paths = [ pkgs.yazi ];
    nativeBuildInputs = [ pkgs.makeWrapper ];
    postBuild = ''
      wrapProgram $out/bin/yazi --set-default YAZI_FILE_ONE ${fileLimited}
    '';
  };

  # 何もしない preloader。ネットワーク上では見えている画像・動画・PDF を全部先読み
  # (サムネイル生成) すると、カーソル位置のプレビューがその後ろで待たされるため無効にする。
  nopreload = pkgs.writeTextDir "main.lua" ''
    local M = {}
    function M:preload() return true end
    return M
  '';

  netGlobs = map (p: "${removeSuffix "/" p}/**") cfg.yazi.networkPaths;
in {
  options.programs.tuiUtils = {
    enable = mkEnableOption "TUI utilities (apps, fonts, yazi, settings)";

    user = mkOption {
      type = types.str;
      default = "applepie";
      description = "yazi の設定 (Home Manager) を適用するユーザー";
    };

    yazi.networkPaths = mkOption {
      type = types.listOf types.str;
      default = optionals config.services.sambaMount.enable
        (attrNames config.services.sambaMount.mounts);
      defaultText = literalExpression "attrNames config.services.sambaMount.mounts";
      description = ''
        ネットワーク上のディレクトリ。配下では MIME を拡張子で判定し (mime-ext)、
        プレビューの先読みをしない。
      '';
    };
  };

  config = mkIf cfg.enable {
    home-manager.users.${cfg.user}.programs.yazi = {
      enable = true;
      package = yaziWrapped;
      plugins = {
        mime-ext = pkgs.yaziPlugins.mime-ext;
        inherit nopreload;
      };
      # 拡張子 DB にないファイルは file(1) にフォールバック (上記の 64KiB 制限付き)
      initLua = ''
        require("mime-ext.local"):setup { fallback_file1 = true }
      '';
      settings.mgr.show_hidden = true;
      settings.plugin = mkIf (netGlobs != [ ]) {
        prepend_fetchers = map (g: {
          url = g; run = "mime-ext.local"; prio = "high"; group = "mime";
        }) netGlobs;
        prepend_preloaders = map (g: { url = g; run = "nopreload"; }) netGlobs;
      };
    };

    environment.systemPackages = with pkgs; [
      apps
      fonts
      settings

      # ファイルマネージャ (yazi 本体は Home Manager 側) のプレビュー用
      ffmpegthumbnailer # 動画サムネイル
      poppler-utils     # PDF
      _7zz              # アーカイブ
      resvg             # SVG
      imagemagick       # フォント等
      chafa             # 端末で画像表示
      fd
      xclip

      # 設定系 TUI
      bluetui
      wiremix
      isd
      btop
      ncdu
      nix-tree

      # TUI で代替できないもの
      arandr
      lxappearance
    ];
  };
}
