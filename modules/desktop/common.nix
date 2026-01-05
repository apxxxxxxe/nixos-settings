# Common Desktop Settings Module
# System-level xkb/libinput settings shared by all desktop environments
{ config, lib, pkgs, ... }:

{
  # X11 server (required by all DEs)
  services.xserver.enable = true;

  # System-level xkb settings - defaults for X11 sessions
  # GNOME/KDE can override via their settings apps (dconf/kxkbrc)
  # Wayland sessions use each DE's native settings
  services.xserver.xkb = {
    layout = "us";
    variant = "";
    options = "grp:alt_space_toggle, ctrl:nocaps";
  };

  # libinput settings - system defaults
  services.libinput = {
    enable = true;
    touchpad = {
      naturalScrolling = true;
      accelSpeed = "0.5";
      tappingDragLock = true;
    };
  };

  # Laptop lid behavior (applies to all sessions)
  services.logind.settings.Login = {
    HandleLidSwitch = "suspend";
    HandleLidSwitchExternalPower = "suspend";
    HandleLidSwitchDocked = "ignore";
  };
}
