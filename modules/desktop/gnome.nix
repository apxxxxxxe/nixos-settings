# GNOME Desktop Environment Module
{ config, lib, pkgs, ... }:

with lib;

let
  cfg = config.services.desktop;
in {
  config = mkIf (cfg.enable && cfg.enableGnome) {
    services.desktopManager.gnome.enable = true;
    services.gnome.gnome-remote-desktop.enable = true;

    environment.systemPackages = with pkgs; [
      gnome-tweaks
    ];
  };
}
