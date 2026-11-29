# Windows VM Module
# NixOS module for declarative Windows 11 VM management using dockur/windows
{ config, pkgs, lib, ... }:

with lib;

let
  cfg = config.services.windowsVM;

  # OEM files for automatic setup during Windows installation
  oemFiles = pkgs.runCommand "windows-oem" {} ''
    mkdir -p $out
    cp ${./oem/install.bat} $out/install.bat
    cp ${./oem/setup.ps1} $out/setup.ps1
    cp ${./oem/winget-config.yaml} $out/winget-config.yaml
  '';

  # Files placed in the shared folder (<sharedDir>/provision) to re-apply the
  # declarative configuration to an existing VM
  provisionFiles = pkgs.runCommand "windows-provision" {} ''
    mkdir -p $out
    cp ${./provision/provision.bat} $out/provision.bat
    cp ${./provision/provision.ps1} $out/provision.ps1
    cp ${./oem/winget-config.yaml} $out/winget-config.yaml
  '';

  image = "docker.io/dockurr/windows:${cfg.imageTag}";

  # Management command: win start|stop|snapshot|restore|reset|provision|...
  winCli = pkgs.writeShellApplication {
    name = "win";
    runtimeInputs = with pkgs; [ coreutils findutils gnused freerdp xdg-utils ];
    text = ''
      WIN_NAME=${escapeShellArg cfg.name}
      WIN_DATA_DIR=${escapeShellArg (toString cfg.dataDir)}
      WIN_SNAP_DIR=${escapeShellArg (toString cfg.snapshotDir)}
      WIN_SHARED_DIR=${escapeShellArg (toString cfg.sharedDir)}
      WIN_PROVISION_SRC=${provisionFiles}
      WIN_RDP_PORT=${toString cfg.rdpPort}
      WIN_USER=${escapeShellArg cfg.username}
      WIN_PASSWORD=${escapeShellArg cfg.password}
      WIN_IMAGE=${escapeShellArg image}
    '' + builtins.readFile ./win.sh;
  };

in {
  options.services.windowsVM = {
    enable = mkEnableOption "Windows 11 VM via Podman (dockur/windows)";

    name = mkOption {
      type = types.str;
      default = "windows";
      description = "Container name for the Windows VM";
    };

    ram = mkOption {
      type = types.str;
      default = "4G";
      description = "RAM size for the VM (e.g., 4G, 8G)";
    };

    cpuCores = mkOption {
      type = types.str;
      default = "4";
      description = "Number of CPU cores for the VM";
    };

    diskSize = mkOption {
      type = types.str;
      default = "64G";
      description = "Disk size for the VM (e.g., 64G, 128G)";
    };

    dataDir = mkOption {
      type = types.path;
      default = /var/lib/windows-vm;
      description = "Directory for VM persistent storage";
    };

    rdpPort = mkOption {
      type = types.port;
      default = 3390;
      description = ''
        Host port (bound to 127.0.0.1) forwarded to the VM's RDP port 3389.
        Defaults to 3390 so that it does not collide with the host's XRDP (3389).
      '';
    };

    imageTag = mkOption {
      type = types.str;
      default = "5.14";
      example = "6.06";
      description = ''
        Tag of docker.io/dockurr/windows. Pinned so that the VM's behaviour does
        not change silently; bump it deliberately (take a snapshot first).
      '';
    };

    snapshotDir = mkOption {
      type = types.path;
      default = /var/lib/windows-vm-snapshots;
      description = ''
        Directory where `win snapshot` stores copies of the VM disk.
        Kept outside dataDir so that the container never sees it.
      '';
    };

    sharedDir = mkOption {
      type = types.path;
      default = /var/lib/windows-vm-shared;
      description = ''
        Host directory shared with the guest (Windows: "Shared" on the desktop, Z:).
        `provision/` inside it is managed by this module.
      '';
    };

    username = mkOption {
      type = types.str;
      default = "user";
      description = "Windows account name (created at install time; also used by `win rdp`).";
    };

    password = mkOption {
      type = types.str;
      default = "password";
      description = ''
        Windows account password, used at install time and passed to `win rdp`
        so that no prompt is needed. It ends up in the world-readable Nix store,
        so use a throwaway value (the VM is reachable only via 127.0.0.1).
        Changing it does not change the password of an already installed VM.
      '';
    };

    sharedDirOwner = mkOption {
      type = types.str;
      default = "root";
      description = "Owner of sharedDir on the host (e.g. your login user).";
    };
  };

  config = mkIf cfg.enable {
    # Required packages
    environment.systemPackages = [
      pkgs.freerdp
      winCli
    ];

    # Podman configuration
    virtualisation = {
      podman = {
        enable = true;
        dockerCompat = true;
        defaultNetwork.settings.dns_enabled = true;
      };

      oci-containers = {
        backend = "podman";

        containers.${cfg.name} = {
          inherit image;
          user = "root:root";
          autoStart = false;  # Manual start: sudo systemctl start podman-windows.service

          environment = {
            VERSION = "win11";
            RAM_SIZE = cfg.ram;
            CPU_CORES = cfg.cpuCores;
            DISK_SIZE = cfg.diskSize;
            # Japanese language and keyboard
            LANGUAGE = "Japanese";
            REGION = "ja-JP";
            # User credentials
            USERNAME = cfg.username;
            PASSWORD = cfg.password;
          };

          ports = [
            "127.0.0.1:8006:8006"       # Web VNC access
            # RDP: host rdpPort -> container 3389 (avoid conflict with host XRDP on 3389)
            "127.0.0.1:${toString cfg.rdpPort}:3389/tcp"
            "127.0.0.1:${toString cfg.rdpPort}:3389/udp"
          ];

          volumes = [
            "${toString cfg.dataDir}:/storage"
            "${oemFiles}:/oem:ro"
            "${toString cfg.sharedDir}:/shared"
          ];

          extraOptions = [
            "--device=/dev/kvm"
            "--device=/dev/net/tun"
            "--cap-add=NET_ADMIN"
            # Podman drops NET_RAW by default; without it dockur's dnsmasq fails and
            # it falls back to user-mode networking (passt), which is fragile
            "--cap-add=NET_RAW"
            "--stop-timeout=120"
          ];
        };
      };
    };

    # Create data directory
    systemd.tmpfiles.rules = [
      "d ${toString cfg.dataDir} 0755 root root -"
      "d ${toString cfg.snapshotDir} 0700 root root -"
      "d ${toString cfg.sharedDir} 0755 ${cfg.sharedDirOwner} root -"
    ];

    # Refresh <sharedDir>/provision with the current declarative config on every start
    systemd.services."podman-${cfg.name}".preStart = mkBefore ''
      rm -rf ${escapeShellArg "${toString cfg.sharedDir}/provision"}
      mkdir -p ${escapeShellArg "${toString cfg.sharedDir}/provision"}
      cp -r --no-preserve=mode,ownership ${provisionFiles}/. ${escapeShellArg "${toString cfg.sharedDir}/provision"}/
      chmod -R a+rX ${escapeShellArg "${toString cfg.sharedDir}/provision"}
    '';

    # Shell aliases (compatibility; prefer the `win` command)
    programs.zsh.shellAliases = {
      win-start = "win start";
      win-stop = "win stop";
      win-status = "win status";
      win-rdp = "win rdp";
      win-web = "win web";
      win-reset = "win reset";
    };
  };
}
