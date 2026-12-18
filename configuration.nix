# Edit this configuration file to define what should be installed on
# your system.  Help is available in the configuration.nix(5) man page
# and in the NixOS manual (accessible by running ‘nixos-help’).

let
  user1 = "applepie";
in
  { config, lib, pkgs, ... }:
  {
    disabledModules = [ "services/networking/xrdp.nix" ];

    imports =
      [ # Include the results of the hardware scan.
        ./hardware-configuration.nix
        ./modules/mic-denoise.nix
        ./modules/windows-vm
        ./modules/physical-windows-vm.nix
        ./modules/desktop  # デスクトップ環境モジュール（wm.nix を含む）
        ./modules/samba-mount.nix
        ./modules/tui-utils.nix
        ./modules/laptop-power.nix
        ./modules/bluetooth-adapters.nix
        ./modules/nvidia.nix
        ./modules/skk
        ./modules/claunch
        ./modules/file-manager.nix
        ./modules/wine
        ./pkgs/xrdp.nix
      ]
      # マシン固有の設定 (git 管理外)。なければ読み込まない
      ++ lib.optional (builtins.pathExists ./local.nix) ./local.nix;

    # Windows VM
    services.windowsVM = {
      enable = true;
      sharedDirOwner = user1;
    };

    # 実機の Windows (デュアルブート) を libvirt で起動する。有効化とディスクの指定は local.nix で行う
    services.physicalWindowsVM.user = user1;

    # マイク入力のノイズ除去 (DeepFilterNet)。有効化と対象マイクの指定は local.nix で行う

    # TUI ユーティリティ (apps / fonts / yazi / settings)
    programs.tuiUtils.enable = true;

    # 選択式ランチャー (claunch) とクイック設定パネル。マウスの指定は local.nix で行う
    programs.claunch.enable = true;

    # GUI のファイルマネージャ (Thunar)
    services.fileManager.enable = true;

    # Wine（伺か / SSP 用）。~/.wine を仮想デスクトップ (1 枚のウィンドウ「SSP - Wine デスクトップ」) の中で動かす
    programs.wineSetup.enable = true;

    # Desktop environment: "wm", "gnome", "kde"
    services.desktop.type = "wm";
    # WM 設定（services.desktop.type = "wm" のときに適用）
    # DPI (services.desktopWM.dpi) は環境ごとに適した値が違うので local.nix で指定する (未指定なら 96)
    services.desktopWM = {
      defaultWM = "qtile";
      # niri (Wayland) をログイン画面のセッション一覧に追加する (modules/desktop/niri.nix)
      niri.enable = true;
    };

    # Bootloader: 新規インストール時は初期値を元ファイルからコピーすること
    boot.loader.systemd-boot.enable = true;
    # ブートメニューに出す世代数の上限 (世代自体は削除されない)
    boot.loader.systemd-boot.configurationLimit = 5;
    boot.loader.efi.canTouchEfiVariables = true;

    # iptables modules for Podman networking
    boot.kernelModules = [ "ip_tables" "iptable_nat" ];

    # Tell Xorg to use the nvidia driver (also valid for Wayland)
    # services.xserver.videoDrivers = ["nvidia"];

    # xbox controller
    hardware.xpadneo.enable = true;

    # JIS キーボードの「\ _ ろ」キー (KEY_RO) を左 Super として使う
    # XKB で設定すると fcitx5 がレイアウトを上書きするため、evdev レベルの keyd で変換する
    # 対象はノート PC 内蔵キーボード (AT Translated Set 2 keyboard) のみ。
    # 7sKB など QMK キーボードは自前で同等の機能を持つので keyd を通さない。
    services.keyd = {
      enable = true;
      keyboards.default = let
        # tap-hold (overloadt2) にしているキー
        tapHoldKeys = [ "v" "m" "c" "comma" "slash" ];
        withMod = mod: lib.genAttrs tapHoldKeys (k: "${mod}-${k}");
      in {
        ids = [ "0001:0001" ];
        # 7sKB (7skb.vil) のキーマップを元にした割り当て
        settings.main = {
          ro = "layer(meta)";

          # Ctrl と CapsLock を入れ替え (XKB の ctrl:swapcaps の代わり)
          capslock = "layer(control)";
          leftcontrol = "capslock";

          # 親指キー: 無変換=Esc, 変換=Enter, かな=右Alt, その右 (元の右Alt)=Super
          # 修飾キーは keyd の推奨どおり layer(...) で指定する (altgr = 右Alt, meta = Super)
          muhenkan = "esc";
          henkan = "enter";
          katakanahiragana = "layer(altgr)";
          rightalt = "layer(meta)";

          # 「/」キー: 単押しで /、長押し (200ms) で Super (QMK の Mod-Tap 相当)
          slash = "overloadt2(meta, slash, 180)";

          # レイヤーキー (単押しで元のキー、長押しでレイヤー)
          # 7sKB (QMK, Permissive Hold あり) に合わせる: 180ms 以上押すか、押している間に
          # 他キーを押して離したらレイヤー。lettermod の「直前の入力から 150ms は常にタップ」は
          # レイヤーに入りたいのに文字が出ることが多いので使わない。
          v = "overloadt2(layer1, v, 180)";
          m = "overloadt2(layer1, m, 180)";
          c = "overloadt2(layer2, c, 180)";
          comma = "overloadt2(layer2, comma, 180)";

          # コンボ (同時押し)
          "j+k" = "minus";
          "u+i" = "backspace";
        };

        # レイヤー1 (v / m 長押し): 数字・記号・矢印
        settings.layer1 = {
          q = "1"; w = "2"; e = "3"; r = "4"; t = "5";
          a = "6"; s = "7"; d = "8"; f = "9"; g = "0";
          v = "comma"; b = "dot";
          y = "minus"; u = "equal"; i = "backslash"; o = "grave";
          h = "left"; j = "down"; k = "up"; l = "right";
          comma = "leftbrace"; dot = "rightbrace";
        };

        # レイヤー2 (c / , 長押し): Shift 記号・タブ/履歴移動
        settings.layer2 = {
          q = "S-1"; w = "S-2"; e = "S-3"; r = "S-4"; t = "S-5";
          a = "S-6"; s = "S-7"; d = "S-8"; f = "S-9"; g = "S-0";
          y = "S-minus"; u = "S-equal"; i = "S-backslash"; o = "S-grave";
          h = "A-left"; j = "C-tab"; k = "C-S-tab"; l = "A-right";
          comma = "S-leftbrace"; dot = "S-rightbrace";
        };

        # 修飾キーを押している間は tap-hold キーを即時入力にする。
        # overloadt2 はタップ確定 (キーを離した時点) の修飾キー状態で送るため、
        # Ctrl↓ c↓ Ctrl↑ c↑ だと Ctrl が外れて "c" になってしまう (QMK はイベントを順に処理するので Ctrl+C)。
        # keyd では修飾キーもレイヤーなので、各修飾レイヤーで押下時点の修飾付きキーを割り当てる。
        # (他の修飾キーも同時に押していればそれも付く: Ctrl+Shift+c → C-S-c)
        settings.control = withMod "C";
        settings.shift = withMod "S";
        settings.alt = withMod "A";
        settings.meta = withMod "M";
        settings.altgr = withMod "G";
      };
    };

    # Surface kernel: use stable instead of longterm
    # hardware.microsoft-surface.kernelVersion = "stable";

    # Enable networking
    networking = {
        networkmanager.enable = true;
        hostName = "nixos"; # Define your hostname.
    #   # wireless.enable = true;  # Enables wireless support via wpa_supplicant.
    };

    # Set your time zone.
    time.timeZone = "Asia/Tokyo";
    # Windows とのデュアルブートで時刻がずれないよう、RTC をローカル時刻 (Windows の既定) として扱う
    time.hardwareClockInLocalTime = true;

    # Select internationalisation properties.
    i18n.defaultLocale = "ja_JP.UTF-8";

    i18n.extraLocaleSettings = {
      LC_ADDRESS = "ja_JP.UTF-8";
      LC_IDENTIFICATION = "ja_JP.UTF-8";
      LC_MEASUREMENT = "ja_JP.UTF-8";
      LC_MONETARY = "ja_JP.UTF-8";
      LC_NAME = "ja_JP.UTF-8";
      LC_NUMERIC = "ja_JP.UTF-8";
      LC_PAPER = "ja_JP.UTF-8";
      LC_TELEPHONE = "ja_JP.UTF-8";
      LC_TIME = "ja_JP.UTF-8";
    };

    # SKK (fcitx5-skk + yaskkserv2 による辞書と Google CGI API for Japanese Input)
    services.skk.enable = true;

    i18n.inputMethod = {
      enable = true;
      type = "fcitx5";
      fcitx5.addons = with pkgs; [
        fcitx5-mozc
        fcitx5-gtk
      ];
      # KDE Plasma (Wayland) では Wayland フロントエンドを使う
      # (GTK_IM_MODULE / QT_IM_MODULE を設定しない)
      # X11 の WM / GNOME では従来どおり IM モジュール環境変数を設定する
      fcitx5.waylandFrontend = config.services.desktop.type == "kde";
      # SKK を常に有効にし、初期モードを英数にする (Ctrl+J でひらがな、l で英数に戻る)
      # 先頭の入力メソッドが IME オフの状態にあたるので、SKK を先頭に置く。
      # Ctrl+Space は SKK ⇔ Mozc の切り替えになる
      # ~/.config/fcitx5/profile があるとそちらが優先される
      fcitx5.settings.inputMethod = {
        GroupOrder."0" = "Default";
        "Groups/0" = {
          Name = "Default";
          "Default Layout" = "us";
          DefaultIM = "mozc";
        };
        "Groups/0/Items/0".Name = "skk";
        "Groups/0/Items/1".Name = "mozc";
        "Groups/0/Items/2".Name = "keyboard-us";
      };
      fcitx5.settings.addons.skk.globalSection = {
        InitialInputMode = "Latin";
        Rule = "StickyShift"; # ; を sticky shift にする (modules/skk/rules)
        EggLikeNewLine = "True"; # 確定の Enter をアプリに渡さない (改行・送信しない)
      };
      # Ctrl+Q に続くキーを SKK で処理しない (herdr / tmux のプレフィックス)
      fcitx5.settings.addons.skk.sections.PassThroughPrefixKey."0" = "Control+q";
      # ホットキー: Ctrl+Space で SKK ⇔ 直前に使った IM (Mozc)
      fcitx5.settings.globalOptions = {
        # トリガーキーで IM を順番に切り替えず、先頭の IM ⇔ 直前の IM をトグルする
        Hotkey.EnumerateWithTriggerKeys = "False";
        "Hotkey/TriggerKeys" = {
          "0" = "Control+space";
          "1" = "Zenkaku_Hankaku";
          "2" = "Hangul";
        };
        "Hotkey/EnumerateGroupForwardKeys"."0" = "Super+space";
        "Hotkey/EnumerateGroupBackwardKeys"."0" = "Shift+Super+space";
      };
    };

    fonts = {
      packages = with pkgs; [
        noto-fonts
        noto-fonts-cjk-sans
        noto-fonts-color-emoji
        hackgen-nf-font
      ];
    };

    # Enable CUPS to print documents.
    services.printing.enable = true;

    # bluetooth
    hardware.bluetooth = {
      enable = true;
      powerOnBoot = true;
      settings.General.Experimental = true;
    };
    services.blueman.enable = true;

    # Logitech 無線デバイス (Bolt/Unifying 受信機): udev ルール + Solaar (ペアリング・設定)
    hardware.logitech.wireless.enable = true;
    programs.solaar.enable = true;

    # for playonlinux and else
    hardware.graphics.enable32Bit = true;

    # Enable sound with pipewire.
    services.pulseaudio.enable = false;
    security.rtkit.enable = true;
    services.pipewire = {
      enable = true;
      alsa.enable = true;
      alsa.support32Bit = true;
      pulse.enable = true;
      # If you want to use JACK applications, uncomment this
      #jack.enable = true;

      # use the example session manager (no others are packaged yet so this is enabled by default,
      # no need to redefine it in your config for now)
      #media-session.enable = true;
    };

    # Enable touchpad support (enabled default in most desktopManager).
    # services.xserver.libinput.enable = true;

    # Allow unfree packages
    nixpkgs.config.allowUnfree = true;

    programs.zsh.enable = true;
    programs.dconf.enable = true;

    # バイナリのダイナミックリンクをnix storeに向けてくれる
    programs.nix-ld.enable = true;

    # gdk-pixbuf画像ローダーの有効化（StatusNotifier用SVGアイコン対応）
    programs.gdk-pixbuf = {
      modulePackages = with pkgs; [
        librsvg      # SVG画像フォーマット対応
      ];
    };

    programs.firefox = {
      enable = true;
      languagePacks = ["ja"];
    };


    # List packages installed in system profile. To search, run:
    # $ nix search wget
    environment.systemPackages = with pkgs; [
      xdg-user-dirs

      wget
      git
      git-filter-repo
      gh
      curl
      gnumake
      unzip
      unar
      jq
      mise
      gcc
      gpp
      uv
      pkgsCross.mingw-msvcrt-i686.buildPackages.gcc  # i686-w64-mingw32-gcc
      nodejs_24

      xrdp

      # essential
      go
      deno
      google-drive-ocamlfuse
      rustup
      neovim
      tree-sitter # nvim-treesitter (main) がパーサのビルドに使う
      herdr-desktop # terminal (bin: herdr-app)
      lazygit
      ghq
      fzf
      ripgrep

      pulseaudio # for pactl
      easyeffects

      # cursor theme
      (pkgs.callPackage ./pkgs/breeze-cursor-theme.nix {})
      kdePackages.breeze-icons
			papirus-icon-theme

      spotify
      spotify-tray

      neomutt
      isync

      tree

      # VPN
      wireguard-tools

      bitwarden-desktop
    ];

    # Define a user account. Don't forget to set a password with ‘passwd’.
    users.users."${user1}" = {
      isNormalUser = true;
      description = user1;
      extraGroups = [ "networkmanager" "wheel" "video" "kvm" ]; # video: for backlight control via udev rules, kvm: for Windows VM
      shell = pkgs.zsh;
      packages = with pkgs; [
        # painting
        azpainter
				aseprite

        # hobby
        discord
        spotifyd

        anki

        # markdown editor: obsidian は home.nix の programs.obsidian で管理

				remmina

        # ukagaka: wine / winetricks は modules/wine (programs.wineSetup) で入れる
        # playonlinux
      ];
    };
    programs.steam.enable = true;

    # Some programs need SUID wrappers, can be configured further or are
    # started in user sessions.
    # programs.mtr.enable = true;
    # programs.gnupg.agent = {
    #   enable = true;
    #   enableSSHSupport = true;
    # };

    # List services that you want to enable:

    # Enable the OpenSSH daemon.
    # services.openssh.enable = true;
    services.cron = {
      enable = true;
      # systemCronJobs = [
      #   "*/5 * * * *      root    date >> /tmp/cron.log"
      # ];
    };

    # Open ports in the firewall.
    # networking.firewall.allowedTCPPorts = [ ... ];
    # networking.firewall.allowedUDPPorts = [ ... ];
    # Or disable the firewall altogether.
    # networking.firewall.enable = false;

    # This value determines the NixOS release from which the default
    # settings for stateful data, like file locations and database versions
    # on your system were taken. It‘s perfectly fine and recommended to leave
    # this value at the release version of the first install of this system.
    # Before changing this value read the documentation for this option
    # (e.g. man configuration.nix or on https://nixos.org/nixos/options.html).
    system.stateVersion = "25.11"; # Did you read the comment?

    nix.settings = {
      experimental-features = ["nix-command" "flakes"];
      # neovim-nightly-overlay のビルド済みバイナリ
      extra-substituters = [ "https://nix-community.cachix.org" ];
      extra-trusted-public-keys = [ "nix-community.cachix.org-1:mB9FSh9qf2dCimDSUo8Zy7bkq5CX+/rkCWyvRCYg3Fs=" ];
    };

    # settings on virtualbox
    # guest
    # virtualisation.virtualbox.guest.enable = true;

    networking.firewall.enable = true;
    networking.firewall.allowPing = true;
  }
