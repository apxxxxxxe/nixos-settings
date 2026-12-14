# TUI ユーティリティ
# インストール済みアプリ一覧 / フォント一覧 / ファイルマネージャ / 設定メニューを
# ターミナル上で扱うためのツール群。GUI は TUI で代替できないもの (画面配置・GTK テーマ) だけ。
#
#   apps        デスクトップアプリ一覧 (Enter で起動)
#   apps -p     Nix でインストールしたパッケージ一覧 (Enter で nix-tree)
#   fonts       フォント一覧 + プレビュー (Enter でファミリー名をクリップボードへ)
#   yazi        ファイルマネージャ
#   settings    各種設定ツールのランチャー
#   mouse-speed マウスの速度・加速 (Windows の「ポインターの精度を高める」再現あり, ログイン時に再適用)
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

  # マウスの速度・加速を xinput (libinput) で変更する。
  # 設定は ~/.config/mouse-speed/settings.tsv にデバイス名ごとに保存し、
  # ログイン時に `mouse-speed --restore` (sessionCommands) で再適用する。
  # niri (Wayland) では xinput が使えないので、保存のたびに同じ内容を ~/.config/niri/mouse-speed.kdl
  # (パッチを当てた niri の `input { device "名前" { ... } }`, desktop/niri.nix) にも書き出す。
  # config.kdl に `include optional=true "mouse-speed.kdl"` を書いておけば niri が自動で読み直す。
  #
  # windows プロファイル: Windows の「ポインターの精度を高める」(EPP) を libinput の
  # custom 加速プロファイルで再現する。Windows 7 以降の EPP の計算 (MarkC / esreality の解析):
  #   x   = c / 3.5                       c = 1 回のポーリングで届いたカウント数 (mickey)
  #   px  = Y(x) * (画面 DPI / 150) * m   Y = SmoothMouseX/YCurve の折れ線 (既定値, 外挿あり)
  #                                       m = ポインター速度スライダー (EPP ON: 目盛り 6 = 1.0)
  # Windows はマウスの DPI もポーリングレートも見ず「1 ポーリングあたりのカウント数」で
  # 計算するので、Linux 側でも同じカウントが届く (= マウス本体の DPI 設定が同じ) なら、
  # ポーリングレート R を使って libinput の入力 (カウント/ms) → 出力 (px/ms) に変換できる:
  #   f(v) = R/1000 * m * 96/150 * Y(v * 1000 / R / 3.5)
  # 参考: https://www.esreality.com/post/1945096/
  #       https://donewmouseaccel.blogspot.com/2010/02/windows-mouse-pointer-acceleration_28.html
  mouse-speed = pkgs.writeShellApplication {
    name = "mouse-speed";
    runtimeInputs = with pkgs; [ fzf xinput coreutils gnugrep gnused gawk systemd ];
    text = ''
      conf="''${XDG_CONFIG_HOME:-$HOME/.config}/mouse-speed/settings.tsv"
      niri_kdl="''${XDG_CONFIG_HOME:-$HOME/.config}/niri/mouse-speed.kdl"
      niri=; [ -n "''${NIRI_SOCKET:-}" ] && niri=1

      # 保存済みの設定: name -> value profile hz
      saved() { [ -f "$conf" ] || return 0; awk -F'\t' -v n="$1" -v f="$2" '$1 == n { v = $f } END { print v }' "$conf"; }

      # libinput の加速設定を持つポインタデバイス: id <TAB> name
      devices() {
        if [ -n "$niri" ]; then
          # Wayland では xinput に実デバイスが見えないので udev から (タッチパッドは除く)。id = name
          for e in /sys/class/input/event*; do
            props=$(udevadm info -q property "$e" 2>/dev/null) || continue
            grep -qE '^ID_INPUT_(MOUSE|POINTINGSTICK|TRACKBALL)=1' <<< "$props" || continue
            grep -q '^ID_INPUT_TOUCHPAD=1' <<< "$props" && continue
            cat "$e/device/name"
          done | sort -u | awk '{ print $0 "\t" $0 }'
          return
        fi
        xinput list --short | { grep 'slave  pointer' || true; } | while IFS= read -r line; do
          id=$(sed -n 's/.*id=\([0-9]*\).*/\1/p' <<< "$line")
          name=$(xinput list --name-only "$id")
          if xinput list-props "$id" | grep -q 'libinput Accel Speed ('; then
            printf '%s\t%s\n' "$id" "$name"
          fi
        done
      }

      prop() { xinput list-props "$1" | grep "$2 (" | sed 's/.*:\s*//'; }
      # 現在のプロファイル名と速度 (niri では保存済みの値)
      cur_profile() {
        if [ -n "$niri" ]; then p=$(saved "$1" 3); echo "''${p:-adaptive}"
        else profile_name "$(prop "$1" 'libinput Accel Profile Enabled')"; fi
      }
      cur_speed() {
        if [ -n "$niri" ]; then v=$(saved "$1" 2); echo "''${v:-0}"
        else prop "$1" 'libinput Accel Speed'; fi
      }
      profile_name() {
        case "$(tr -d ' ' <<< "$1")" in
          0,1,0) echo flat ;;
          0,0,1) echo custom ;;
          *) echo adaptive ;;
        esac
      }

      # Windows EPP のカーブを libinput custom の点列に変換する
      # 引数: 速度スライダーの目盛り (1-11) ポーリングレート (Hz)
      # 出力: 1 行目 = step, 2 行目 = 点列 (空白区切り)
      windows_points() {
        awk -v notch="$1" -v hz="$2" 'BEGIN {
          split("0.1 0.2 0.4 0.6 0.8 1.0 1.2 1.4 1.6 1.8 2.0", mult, " ")
          # SmoothMouseXCurve / SmoothMouseYCurve の既定値 (16.16 固定小数点)
          split("0 28181 81920 252969 2621440", X, " ")
          split("0 70141 271360 1244160 29081600", Y, " ")
          for (i = 1; i <= 5; i++) { X[i] /= 65536; Y[i] /= 65536 }
          m = mult[notch] * 96 / 150
          n = 64                                  # libinput の点数の上限
          # 最後の 2 点が最終区間に入るようにし、その先は libinput の外挿で Windows と一致させる
          step = X[4] * 3.5 * hz / 1000 / (n - 4)
          printf "%.8f\n", step
          for (i = 0; i < n; i++) {
            x = i * step * 1000 / hz / 3.5
            for (k = 1; k < 4 && x > X[k + 1]; k++) ;
            y = Y[k] + (Y[k + 1] - Y[k]) * (x - X[k]) / (X[k + 1] - X[k])
            printf "%.5f%s", hz / 1000 * m * y, (i < n - 1 ? " " : "\n")
          }
        }'
      }

      apply() { # id value profile [hz]
        [ -n "$niri" ] && return 0 # niri は save → write_niri_kdl で反映
        case "$3" in
          windows)
            pts=$(windows_points "$2" "''${4:-125}")
            xinput set-prop "$1" 'libinput Accel Profile Enabled' 0 0 1
            # shellcheck disable=SC2046
            xinput set-prop "$1" 'libinput Accel Custom Motion Points' $(sed -n 2p <<< "$pts")
            xinput set-prop "$1" 'libinput Accel Custom Motion Step' "$(sed -n 1p <<< "$pts")"
            ;;
          flat)
            xinput set-prop "$1" 'libinput Accel Profile Enabled' 0 1 0
            xinput set-prop "$1" 'libinput Accel Speed' "$2"
            ;;
          *)
            xinput set-prop "$1" 'libinput Accel Profile Enabled' 1 0 0
            xinput set-prop "$1" 'libinput Accel Speed' "$2"
            ;;
        esac
      }

      save() { # name value profile [hz]
        mkdir -p "$(dirname "$conf")"
        touch "$conf"
        awk -F'\t' -v n="$1" '$1 != n' "$conf" > "$conf.tmp"
        printf '%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "''${4:-}" >> "$conf.tmp"
        mv "$conf.tmp" "$conf"
        write_niri_kdl
      }

      # settings.tsv から niri の設定 (include される) を作る
      write_niri_kdl() {
        [ -f "$conf" ] || return 0
        mkdir -p "$(dirname "$niri_kdl")"
        {
          echo '// mouse-speed が ~/.config/mouse-speed/settings.tsv から生成。直接編集しない'
          echo 'input {'
          while IFS=$'\t' read -r name value profile hz; do
            [ -n "$name" ] || continue
            esc=''${name//\\/\\\\}
            esc=''${esc//\"/\\\"}
            printf '    device "%s" {\n' "$esc"
            case "$profile" in
              windows)
                pts=$(windows_points "$value" "''${hz:-125}")
                printf '        accel-custom step=%s %s\n' "$(sed -n 1p <<< "$pts")" "$(sed -n 2p <<< "$pts")"
                ;;
              *)
                printf '        accel-profile "%s"\n        accel-speed %s\n' "$profile" "$value"
                ;;
            esac
            echo '    }'
          done < "$conf"
          echo '}'
        } > "$niri_kdl.tmp"
        mv "$niri_kdl.tmp" "$niri_kdl"
      }

      case "''${1:-}" in
        --restore)
          [ -f "$conf" ] || exit 0
          [ -n "$niri" ] && { write_niri_kdl; exit 0; }
          devs=$(devices)
          while IFS=$'\t' read -r name value profile hz; do
            awk -F'\t' -v n="$name" '$2 == n { print $1 }' <<< "$devs" | while read -r id; do
              apply "$id" "$value" "$profile" "$hz" || true
            done
          done < "$conf"
          exit 0
          ;;
        --niri-kdl)
          write_niri_kdl
          exit 0
          ;;
        --windows-points)
          windows_points "''${2:-6}" "''${3:-125}"
          exit 0
          ;;
      esac

      list=$(devices | while IFS=$'\t' read -r id name; do
        printf '%s\t%s\t(%s / 速度 %s)\n' "$id" "$name" "$(cur_profile "$id")" "$(cur_speed "$id")"
      done)
      [ -n "$list" ] || { echo "libinput のポインタデバイスが見つかりません" >&2; exit 1; }

      sel=$(fzf --delimiter='\t' --with-nth=2,3 --prompt='device> ' <<< "$list") || exit 0
      id=$(cut -f1 <<< "$sel")
      name=$(cut -f2 <<< "$sel")

      profile=$(printf '%s\n' \
        $'windows\tWindows の「ポインターの精度を高める」を再現' \
        $'adaptive\t加速あり (libinput 標準)' \
        $'flat\t加速なし (移動量に比例)' \
        | fzf --delimiter='\t' --with-nth=1,2 --prompt='加速プロファイル> ' \
          --header="現在: $(cur_profile "$id")" \
        | cut -f1) || exit 0

      hz=
      if [ "$profile" = windows ]; then
        value=$(seq 1 11 | fzf --prompt='Windows のポインター速度の目盛り (1-11, 既定 6)> ' \
          --header='設定 > Bluetooth とデバイス > マウス > マウス ポインターの速度 (20 段階なら ÷2)' \
          --bind 'start:pos(6)') || exit 0
        hz=$(printf '%s\n' 125 250 500 1000 2000 4000 8000 \
          | fzf --prompt='マウスのポーリングレート (Hz)> ' \
            --header='Windows と Linux で同じ値になっている前提 (Logitech Bolt/Unifying は通常 125)') || exit 0
      else
        cur=$(cur_speed "$id")
        value=$(awk 'BEGIN { for (i = 10; i >= -10; i--) printf "%.1f\n", i / 10 }' \
          | fzf --prompt="速度 (-1.0 遅い 〜 1.0 速い, 現在 $cur)> " \
            --header='一覧にない値は入力して Enter' --print-query --bind 'enter:accept-or-print-query' \
          | tail -n1) || exit 0
        awk -v s="$value" 'BEGIN { exit !(s ~ /^-?[0-9]*\.?[0-9]+$/ && s >= -1 && s <= 1) }' \
          || { echo "速度は -1.0〜1.0 で指定してください: $value" >&2; exit 1; }
      fi

      apply "$id" "$value" "$profile" "$hz"
      save "$name" "$value" "$profile" "$hz"
      echo "$name: $profile / $value''${hz:+ / ''${hz}Hz} (保存先: $conf)"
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
      マウスの速度・加速	tui	mouse-speed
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
    # mouse-speed で保存した速度をログイン時に再適用
    services.xserver.displayManager.sessionCommands = ''
      ${mouse-speed}/bin/mouse-speed --restore || true
    '';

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
      mouse-speed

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
