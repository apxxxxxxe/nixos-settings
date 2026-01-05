# KDE Plasma 6 Desktop Environment Module
{ config, lib, pkgs, ... }:

with lib;

let
  cfg = config.services.desktop;
in {
  config = mkIf (cfg.enable && cfg.enableKde) {
    services.desktopManager.plasma6.enable = true;

    environment.systemPackages = with pkgs; [
      kdePackages.kate           # Text editor
      kdePackages.konsole        # Terminal
      kdePackages.dolphin        # File manager
      kdePackages.ark            # Archive manager
      kdePackages.spectacle      # Screenshot
    ];
  };
}
