# Desktop Environment Module
# Enables multiple DEs (GNOME, KDE, tiling WMs) with SDDM as unified display manager
{ config, lib, pkgs, ... }:

with lib;

let
  cfg = config.services.desktop;
in {
  imports = [
    ./common.nix
    ./gnome.nix
    ./kde.nix
    ./wm.nix
  ];

  options.services.desktop = {
    enable = mkEnableOption "Multi-desktop environment setup";

    defaultSession = mkOption {
      type = types.nullOr types.str;
      default = null;
      example = "plasma";
      description = ''
        Default session to select in SDDM.
        Examples: "plasma", "gnome", "qtile", "none+awesome", "none+i3"
      '';
    };

    enableGnome = mkOption {
      type = types.bool;
      default = true;
      description = "Enable GNOME desktop environment";
    };

    enableKde = mkOption {
      type = types.bool;
      default = true;
      description = "Enable KDE Plasma 6 desktop environment";
    };

    enableTilingWMs = mkOption {
      type = types.bool;
      default = true;
      description = "Enable tiling window managers (i3, awesome, qtile)";
    };
  };

  config = mkIf cfg.enable {
    # SDDM as the unified display manager
    services.displayManager.sddm = {
      enable = true;
      wayland.enable = true;
    };

    # Set default session if specified
    services.displayManager.defaultSession = mkIf (cfg.defaultSession != null) cfg.defaultSession;

    # Explicitly disable other display managers
    services.xserver.displayManager.lightdm.enable = mkForce false;
    services.displayManager.gdm.enable = mkForce false;

    # Resolve askPassword conflict between KDE (ksshaskpass) and GNOME (seahorse)
    # Use KDE's ksshaskpass as default since SDDM is the unified DM
    programs.ssh.askPassword = mkIf (cfg.enableKde && cfg.enableGnome)
      (mkForce "${pkgs.kdePackages.ksshaskpass}/bin/ksshaskpass");
  };
}
