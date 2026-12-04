{ config, pkgs, ... }:

{
  # Home Manager needs a bit of information about you and the paths it should
  # manage.
  home.username = "applepie";
  home.homeDirectory = "/home/applepie";

  # This value determines the Home Manager release that your configuration is
  # compatible with. This helps avoid breakage when a new Home Manager release
  # introduces backwards incompatible changes.
  #
  # You should not change this value, even if you update Home Manager. If you do
  # want to update the value, then make sure to first check the Home Manager
  # release notes.
  home.stateVersion = "25.05"; # Please read the comment before changing.

  # The home.packages option allows you to install Nix packages into your
  # environment.
  home.packages = [
    # # Adds the 'hello' command to your environment. It prints a friendly
    # # "Hello, world!" when run.
    # pkgs.hello

    # # It is sometimes useful to fine-tune packages, for example, by applying
    # # overrides. You can do that directly here, just don't forget the
    # # parentheses. Maybe you want to install Nerd Fonts with a limited number of
    # # fonts?
    # (pkgs.nerdfonts.override { fonts = [ "FantasqueSansMono" ]; })

    # # You can also create simple shell scripts directly inside your
    # # configuration. For example, this adds a command 'my-hello' to your
    # # environment:
    # (pkgs.writeShellScriptBin "my-hello" ''
    #   echo "Hello, ${config.home.username}!"
    # '')
  ];

  # Home Manager is pretty good at managing dotfiles. The primary way to manage
  # plain files is through 'home.file'.
  home.file = {
    # # Building this configuration will create a copy of 'dotfiles/screenrc' in
    # # the Nix store. Activating the configuration will then make '~/.screenrc' a
    # # symlink to the Nix store copy.
    # ".screenrc".source = dotfiles/screenrc;

    # # You can also set the file content immediately.
    # ".gradle/gradle.properties".text = ''
    #   org.gradle.console=verbose
    #   org.gradle.daemon.idletimeout=3600000
    # '';
  };

  # Home Manager can also manage your environment variables through
  # 'home.sessionVariables'. These will be explicitly sourced when using a
  # shell provided by Home Manager. If you don't want to manage your shell
  # through Home Manager then you have to manually source 'hm-session-vars.sh'
  # located at either
  #
  #  ~/.nix-profile/etc/profile.d/hm-session-vars.sh
  #
  # or
  #
  #  ~/.local/state/nix/profiles/profile/etc/profile.d/hm-session-vars.sh
  #
  # or
  #
  #  /etc/profiles/per-user/applepie/etc/profile.d/hm-session-vars.sh
  #
  home.sessionVariables = {
    # HiDPI 設定は wm.nix に移動（desktopType = "wm" のとき）
    # KDE/GNOME は各 DE が DPI を管理
  };

  # XDG user directories in English
  xdg.userDirs = {
    enable = true;
    # XDG_*_DIR 環境変数を引き続きエクスポートする (stateVersion < 26.05 での従来動作を明示)
    setSessionVariables = true;
    desktop = "${config.home.homeDirectory}/Desktop";
    documents = "${config.home.homeDirectory}/Documents";
    download = "${config.home.homeDirectory}/Downloads";
    music = "${config.home.homeDirectory}/Music";
    pictures = "${config.home.homeDirectory}/Pictures";
    publicShare = "${config.home.homeDirectory}/Public";
    templates = "${config.home.homeDirectory}/Templates";
    videos = "${config.home.homeDirectory}/Videos";
  };

  # ログイン時の自動起動 (XDG autostart)。WM セッションでは wm.nix の
  # runXdgAutostartIfNone が ~/.config/autostart を処理する。
  # Discord 本体の「スタートアップ時に起動」はオフにしておく: Discord は自前の
  # ~/.config/autostart/discord.desktop を作成/削除し、Exec に store 内の実体パスを
  # 直書きするため、ファイル名を分けて衝突を避ける。
  xdg.autostart = {
    enable = true;
    entries = [
      "${pkgs.writeTextDir "share/applications/discord-autostart.desktop" ''
        [Desktop Entry]
        Type=Application
        Name=Discord
        Exec=${pkgs.lib.getExe' pkgs.discord "discord"} --start-minimized
        Icon=discord
      ''}/share/applications/discord-autostart.desktop"
    ];
  };

  # カーソル/GTK 設定:
  # - WM 環境: modules/desktop/wm.nix で dpi に連動して管理
  # - KDE/GNOME: 各 DE の設定に任せる（パッケージは configuration.nix で提供）

  # fd (fd-ratatui) のフィード取得デーモン
  # バイナリは cargo install --path . で ~/.cargo/bin/fd に入れたものを使う
  systemd.user.services.fd-daemon = {
    Unit = {
      Description = "fd feed polling daemon";
      After = [ "network-online.target" ];
      Wants = [ "network-online.target" ];
    };
    Service = {
      Type = "simple";
      ExecStart = "%h/.cargo/bin/fd daemon";
      Restart = "on-failure";
      RestartSec = 30;
      # 取得中に SIGTERM を受けると周期完了まで待つため、少し長めに待機する
      TimeoutStopSec = 120;
    };
    Install.WantedBy = [ "default.target" ];
  };

  # Obsidian (パッケージもここでインストール)
  # cli.enable: obsidian.json の "cli" を true にし、`obsidian <command>` での CLI 操作を有効化する。
  # obsidian.json は activation 時に既存内容へマージされるため、手動で追加した vault は保持される。
  programs.obsidian = {
    enable = true;
    cli.enable = true;
  };

  # Let Home Manager install and manage itself.
  programs.home-manager.enable = true;
}
