# SKK (fcitx5-skk) + 辞書サーバー (yaskkserv2)
#
# fcitx5-skk は次の順に辞書を引く:
#   1. ユーザー辞書 ~/.local/share/fcitx5/skk/user.dict (UTF-8)
#   2. SKK-JISYO.L (サーバーが落ちていても変換できるように直接読む)
#   3. yaskkserv2 (dictionaries の全辞書 + Google CGI API for Japanese Input)
#
# - google = "notfound" (既定) では、サーバーの辞書に無い見出し語だけを Google に問い合わせる
#   (HTTPS)。問い合わせた見出し語は外部に送信される。送りたくないときは "disable"
# - Google の応答は /var/cache/yaskkserv2 にキャッシュする (入力内容を含むので 0700)
# - libskk は skkserv が切断されると再接続せず、4096 バイトを超える応答も扱えないため、
#   libskk-skkserv.patch で直す
# - libskk-backspace.patch: 変換中 (▼) の BackSpace / C-h を「確定して 1 字削除」から「前の候補」に変える
#   (先頭の候補では ▽ に戻る)
# - fcitx5-skk-passthrough.patch: 英数モードの文字をキーイベントのままアプリに渡す。
#   また PassThroughPrefixKey のキーとその次のキーは、どのモードでもアプリに渡す (入力途中を除く)
# - ~/.local/share/fcitx5/skk/dictionary_list があると (fcitx5-configtool で辞書を編集すると作られる)
#   ここで設定した辞書リストは使われない
{ config, lib, pkgs, ... }:

let
  cfg = config.services.skk;

  yaskkserv2 = pkgs.callPackage ../../pkgs/yaskkserv2 { };

  dictionary = pkgs.runCommand "skk-dictionary.yaskkserv2"
    { nativeBuildInputs = [ yaskkserv2 ]; }
    ''
      files=()
      for d in ${lib.escapeShellArgs (map (d: "${d}/share/skk") cfg.dictionaries)}; do
        files+=("$d"/*)
      done
      yaskkserv2_make_dictionary --utf8 --dictionary-filename="$out" "''${files[@]}"
      test -s "$out"
    '';

  libskk = pkgs.libskk.overrideAttrs (old: {
    patches = (old.patches or [ ]) ++ [ ./libskk-skkserv.patch ./libskk-backspace.patch ];
    # ; を sticky shift にするルール。~/.config/libskk/rules に同名のものがあればそちらが優先される
    postInstall = (old.postInstall or "") + ''
      cp -r ${./rules/StickyShift} $out/share/libskk/rules/StickyShift
    '';
  });

  dictionaryList = pkgs.writeText "dictionary_list" ''
    type=file,file=$FCITX_CONFIG_DIR/skk/user.dict,mode=readwrite,encoding=UTF-8
    type=file,file=${pkgs.skkDictionaries.l}/share/skk/SKK-JISYO.L,mode=readonly
    type=server,host=127.0.0.1,port=${toString cfg.port},encoding=UTF-8
  '';

  fcitx5-skk = (pkgs.fcitx5-skk.override { inherit libskk; }).overrideAttrs (old: {
    patches = (old.patches or [ ]) ++ [ ./fcitx5-skk-passthrough.patch ];
    postInstall = (old.postInstall or "") + ''
      install -m644 ${dictionaryList} $out/share/fcitx5/skk/dictionary_list
    '';
  });
in
{
  options.services.skk = {
    enable = lib.mkEnableOption "fcitx5-skk と辞書サーバー (yaskkserv2)";

    dictionaries = lib.mkOption {
      type = lib.types.listOf lib.types.package;
      default = with pkgs.skkDictionaries; [
        l # 基本
        jinmei # 人名
        fullname # 著名人
        geo # 地名
        propernoun # 固有名詞
        station # 駅名
        zipcode # 郵便番号
        emoji # 絵文字
      ];
      defaultText = lib.literalExpression
        "with pkgs.skkDictionaries; [ l jinmei fullname geo propernoun station zipcode emoji ]";
      description = "サーバーで引く SKK 辞書 (share/skk 以下に辞書を持つパッケージ)。先のものほど候補が前に出る。";
    };

    google = lib.mkOption {
      type = lib.types.enum [ "notfound" "first" "last" "disable" ];
      default = "notfound";
      description = ''
        Google CGI API for Japanese Input を使うタイミング。
        notfound: 辞書に無いとき / first・last: 毎回 (辞書の候補の前・後、変換のたびに通信する) / disable: 使わない。
      '';
    };

    googleTimeoutMs = lib.mkOption {
      type = lib.types.ints.between 0 300000;
      default = 1000;
      description = "Google への問い合わせのタイムアウト (ミリ秒)。この間は変換が待たされる。";
    };

    port = lib.mkOption {
      type = lib.types.port;
      default = 1178;
      description = "yaskkserv2 のポート (127.0.0.1 のみ)。";
    };
  };

  config = lib.mkIf cfg.enable {
    i18n.inputMethod.fcitx5.addons = [ fcitx5-skk ];

    systemd.services.yaskkserv2 = {
      description = "yaskkserv2 (SKK dictionary server)";
      wantedBy = [ "multi-user.target" ];
      after = [ "network.target" ];
      serviceConfig = {
        ExecStart = lib.escapeShellArgs [
          (lib.getExe yaskkserv2)
          "--no-daemonize"
          "--listen-address=127.0.0.1"
          "--port=${toString cfg.port}"
          "--midashi-utf8"
          "--google-japanese-input=${cfg.google}"
          "--google-timeout-milliseconds=${toString cfg.googleTimeoutMs}"
          "--google-cache-filename=/var/cache/yaskkserv2/google.cache"
          "${dictionary}"
        ];
        # ポートのバインドに失敗しても終了コードは 0 なので on-failure では再起動されない
        Restart = "always";
        RestartSec = 5;
        DynamicUser = true;
        CacheDirectory = "yaskkserv2";
        CacheDirectoryMode = "0700";
        CapabilityBoundingSet = "";
        NoNewPrivileges = true;
        PrivateDevices = true;
        ProtectHome = true;
        ProtectKernelTunables = true;
        ProtectKernelModules = true;
        ProtectControlGroups = true;
        RestrictAddressFamilies = [ "AF_INET" "AF_INET6" "AF_UNIX" ];
      };
    };
  };
}
