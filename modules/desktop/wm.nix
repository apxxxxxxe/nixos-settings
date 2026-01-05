# Tiling Window Manager Desktop Module
{ config, pkgs, lib, ... }:

with lib;

let
  cfg = config.services.desktop;
  wmCfg = config.services.desktopWM;

  # DPI scale calculation: 96 dpi = 1x, 192 dpi = 2x
  scaleFactor = wmCfg.dpi / 96.0;
  cursorSize = builtins.floor (24 * scaleFactor);

  # Rofi themes collection
  rofiThemesCollection = pkgs.fetchFromGitHub {
    owner = "newmanls";
    repo = "rofi-themes-collection";
    rev = "ec731cef79d39fc7ae12ef2a70a2a0dd384f9730";
    sha256 = "0bwi5qnynajmxk6jykk1lim37wz6syvg5rb9lbbmkyvyxb415b7p";
  };

  # Picom configuration file content
  picomConfig = ''
    # Backend
    backend = "glx";
    vsync = true;

    # Shadow
    shadow = true;
    shadow-radius = 7;
    shadow-opacity = 0.5;
    shadow-offset-x = -7;
    shadow-offset-y = -7;
    shadow-exclude = [
      "name = 'Notification'",
      "class_g = 'Conky'",
      "window_type = 'dock'",
      "window_type = 'desktop'"
    ];

    # Opacity
    opacity-rule = [
      "85:window_type = 'dock'"
    ];

    # Corner radius
    corner-radius = 12;

    # Blur (dock only)
    blur-method = "dual_kawase";
    blur-size = 10;
    blur-background-exclude = [
      "window_type != 'dock'"
    ];
  '';
in {
  options.services.desktopWM = {
    defaultWM = mkOption {
      type = types.enum [ "awesome" "i3" "qtile" ];
      default = "awesome";
      description = "Default window manager for login session and XRDP";
    };

    dpi = mkOption {
      type = types.int;
      default = 96;
      description = "Display DPI for Xft and cursor scaling (96 = standard, 192 = 2x HiDPI)";
    };
  };

  config = mkIf (cfg.enable && cfg.enableTilingWMs) {
    services.xserver.windowManager = {
      i3.enable = true;
      awesome.enable = true;
      qtile = {
        enable = true;
        extraPackages = python3Packages: with python3Packages; [
          pyxdg          # Required for StatusNotifier icon search
          qtile-extras
        ];
      };
    };

    # DPI settings via session commands (applies to all X11 sessions)
    services.xserver.displayManager.sessionCommands = ''
      ${pkgs.xorg.xrdb}/bin/xrdb -merge <<EOF
      Xft.dpi: ${toString wmCfg.dpi}
      Xft.autohint: 0
      Xft.lcdfilter: lcddefault
      Xft.hintstyle: hintfull
      Xft.hinting: 1
      Xft.antialias: 1
      Xft.rgba: rgb
      Xcursor.size: ${toString cursorSize}
      EOF
    '';

    # WM-specific utilities
    programs.nm-applet.enable = true;
    programs.light.enable = true;  # Backlight control

    # XRDP configuration
    services.xrdp.enable = true;
    services.xrdp.openFirewall = true;
    services.xrdp.defaultWindowManager = wmCfg.defaultWM;

    # WM packages (picom included for manual startup)
    environment.systemPackages = with pkgs; [
      # For i3
      feh
      dunst
      # For awesome
      bc
      acpi
      rofi
      pavucontrol
      pamixer
      networkmanagerapplet
      # Compositor (started by WM config, not as system service)
      picom
    ];

    # Disable system-wide picom service - will be started by WM configs
    services.picom.enable = false;

    # Home Manager configuration for WM-specific user settings
    home-manager.users.applepie = { config, ... }: {
      # Picom config file (WM configs will start picom with this)
      xdg.configFile."picom/picom.conf".text = picomConfig;

      # Session-specific environment variables for HiDPI
      # Only applied in tiling WM sessions
      xsession.profileExtra = ''
        case "$XDG_CURRENT_DESKTOP" in
          *i3*|*awesome*|*qtile*|"")
            export GDK_SCALE=${toString (if scaleFactor >= 1.5 then 2 else 1)}
            export GDK_DPI_SCALE=${toString (if scaleFactor >= 1.5 then 0.5 else 1)}
            export QT_AUTO_SCREEN_SCALE_FACTOR=1
            export QT_SCALE_FACTOR=${toString scaleFactor}
            ;;
        esac
      '';

      # Cursor and GTK settings
      home.pointerCursor = {
        name = "BreezeX-Light";
        package = pkgs.callPackage ../../pkgs/breeze-cursor-theme.nix {};
        size = cursorSize;
        gtk.enable = true;
        x11.enable = true;
      };

      gtk = {
        enable = true;
        gtk2.force = true;  # Prevent KDE from overwriting symlinks
        gtk3.extraConfig = {
          gtk-cursor-theme-size = cursorSize;
        };
      };

      # Rofi themes collection
      xdg.dataFile."rofi/themes".source = "${rofiThemesCollection}/themes";
    };
  };
}
