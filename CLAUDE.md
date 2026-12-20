# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Repository Overview

This is a personal NixOS system configuration repository that defines a complete declarative system setup for a development workstation. The configuration includes desktop environment (i3/awesome WM), Japanese localization, advanced audio processing with noise cancellation, and extensive development tools.

## Common Development Commands

### System Management (Flakes)
`hardware-configuration.nix` と `local.nix` はマシン固有のため git 管理外 (.gitignore)。git flake (`.#nixos`) からは見えないので、必ず `path:` 形式で flake を指定すること。

環境依存の設定 (LAN 内サーバーの IP、マウント先など) はリポジトリに直書きせず、汎用モジュールを `modules/` に置いて値を `local.nix` で指定する。`local.nix` は存在する場合のみ import される。

`path:` flake は git 管理外のファイルも含めて Nix store (誰でも読める) にコピーするため、パスワード等の秘密情報は `/etc/nixos` 配下に置かないこと (例: Samba 認証情報は `/etc/samba/*-credentials`)。

```bash
# Apply configuration changes (flakes)
sudo nixos-rebuild switch --flake path:/etc/nixos#nixos

# Test configuration without making it permanent (flakes)
sudo nixos-rebuild test --flake path:/etc/nixos#nixos

# Build configuration without applying (flakes)
sudo nixos-rebuild build --flake path:/etc/nixos#nixos

# Preview changes without building (flakes)
sudo nixos-rebuild dry-build --flake path:/etc/nixos#nixos

# Rollback to previous generation
sudo nixos-rebuild --rollback switch

# Update flake inputs
nix flake update

# Using SUDO_ASKPASS for password prompts (useful for scripts/automation)
SUDO_ASKPASS=/home/applepie/.local/bin/askpass sudo nixos-rebuild switch --flake path:/etc/nixos#nixos
```

### Home Manager Commands
```bash
# Apply Home Manager configuration (integrated with NixOS rebuild)
# Home Manager changes apply automatically with nixos-rebuild

# Switch Home Manager configuration independently
home-manager switch --flake .#applepie

# Check Home Manager generations
home-manager generations
```

### Legacy Commands (without flakes)
```bash
# Apply configuration changes (legacy)
sudo nixos-rebuild switch

# Test configuration (legacy)
sudo nixos-rebuild test
```

### Package Management
```bash
# Search for packages
nix search nixpkgs packagename

# Update flake inputs
nix flake update

# Show flake info
nix flake show
```

## Architecture and Structure

### Core Configuration Files
- **`flake.nix`**: Flakes configuration defining inputs (nixpkgs, neovim-flake, home-manager) and system output
- **`configuration.nix`**: Main system configuration with user setup, desktop environment, packages, and services
- **`home.nix`**: Home Manager configuration for user-specific settings and XDG directories
- **`xdg-config.nix`**: XDG configuration module for user directory setup
- **`hardware-configuration.nix`**: Auto-generated hardware-specific settings (boot, filesystems, drivers)
- **`local.nix`**: Machine-specific settings (git-ignored, optional), e.g. `services.sambaMount` values
- **`install.sh`**: Installation script that replaces `/etc/nixos` with repository content
- **`samba-setup.sh`**: Interactive script that writes `services.sambaMount` entries into `local.nix` (marker-delimited block per mount point) and the credentials file under `/etc/samba` (root 0600). Subcommands: `add` (default), `list`, `remove <mountpoint>`

### Modular Components
- **`modules/mic-denoise.nix`**: Microphone noise suppression with a PipeWire filter-chain (`services.micDenoise`; enable and `target` = physical mic node.name set in `local.nix`). Creates the virtual source `mic_denoise_source` (made the default source via `priority.session`); `engine` = `deepfilternet` (default, LADSPA from the `deepfilternet` package) or `rnnoise`; `controls` overrides LADSPA control values by port name. `node.dont-fallback`: when the mic is absent the source is silent instead of falling back to another input (e.g. the capture card)
- **`modules/bluetooth-adapters.nix`**: Disables USB Bluetooth adapters for Linux (`hardware.bluetoothAdapters.disabledUsb = [ "vvvv:pppp" ]`, set in `local.nix`; udev `authorized=0`). Used for dual boot: Windows uses the onboard MediaTek adapter, Linux the CSR8510 dongle, so the same earbuds can be paired from both OSes without sharing link keys
- **`modules/nvidia.nix`**: NVIDIA proprietary driver (`hardware.nvidiaGpu.enable`, set in `local.nix`; open kernel module by default, KMS, VRAM save on suspend, VA-API). Monitors are on the NVIDIA outputs (no PRIME). Do not combine with `services.physicalWindowsVM.gpu` (assertion)
- **`modules/desktop/`**: Desktop environment selection (`services.desktop.type` = `wm` / `gnome` / `kde`). `wm.nix` (`services.desktopWM`): i3/awesome/qtile, LightDM, XRDP, picom. i3 (config in dotfiles `i3/`, ported from qtile) gets i3blocks, snixembed (SNI tray icons → i3bar XEmbed tray), wmname and jq via `windowManager.i3.extraPackages`. `dpi` is machine-specific and set in `local.nix` (default 96); Xft.dpi, Xcursor size, GDK_SCALE/GDK_DPI_SCALE and the Home Manager cursor size are derived from it (applied at next login). One fixed value per machine: per-monitor DPI, auto-switching on external monitors and XRDP-specific DPI are not handled. `niri.nix` (`services.desktopWM.niri.enable`): adds the niri Wayland session to LightDM alongside the X WMs (default session unchanged); xwayland-satellite for X apps, fuzzel/swaylock for the default config (`~/.config/niri/config.kdl`, generated on first start; named workspaces 1–9), Quickshell (`qs`) as the bar (config in dotfiles `.config/quickshell`: niri IPC event stream → workspaces with window icons in layout order) and the wallpaper (`widgets/Wallpaper.qml`: random image per monitor from `~/.wallpapers`, same rules as qtile), picom limited to `XDG_SESSION_TYPE=x11`, NVIDIA VRAM application profile. niri is patched (`niri-device-accel.patch`, tests disabled) to add per-device pointer acceleration `input { device "name" { accel-profile; accel-speed; accel-custom step=… points… } }` (libinput custom profile)
- **`modules/samba-mount.nix`**: Generic CIFS mount module (`services.sambaMount.mounts.<mountpoint>`); values are set in `local.nix`
- **`modules/tui-utils.nix`**: TUI utilities (`programs.tuiUtils.enable`): `apps` (desktop apps / `-p` Nix packages), `fonts` (font list + preview), `settings` (launcher for nmtui, bluetui, wiremix, isd, etc.), `mouse-speed` (per-device libinput accel incl. a Windows EPP curve; X: xinput + `--restore` at login; niri: writes `~/.config/niri/mouse-speed.kdl`, included from config.kdl with `include optional=true "mouse-speed.kdl"`), yazi via Home Manager (fast MIME detection; no preloading under `programs.tuiUtils.yazi.networkPaths`, default = sambaMount mount points)
- **`modules/windows-vm/`**: Windows 11 VM in a Podman container (dockur/windows, image tag pinned by `imageTag`). `win` command (`win.sh`): start/stop/rdp/web, `snapshot`/`snapshots`/`restore`/`delete` (stopped-copy of the disk to `snapshotDir`), `reset` (auto `pre-reset-*` snapshot first), `provision` (re-apply `oem/winget-config.yaml` to an existing VM via the shared folder `sharedDir` → `Z:\provision\provision.bat`). `oem/` runs only at first install
- **`modules/physical-windows-vm.nix`**: Boots the dual-boot physical Windows as a libvirt/QEMU VM using the same disk (`services.physicalWindowsVM`; enable and the boot disk set in `local.nix`: `disks` = by-id block devices shown as emulated NVMe (`diskBus = "nvme"`, default) or SATA, or `pciDevices` = PCI addresses passed through with VFIO). The VM's boot disk bus must match the physical one: booting the VM via SATA made Windows set `stornvme\StartOverride` (demand start) and the physical boot failed with 0x7B. Domain XML is defined declaratively by `physical-windows-vm-define.service` (virt-manager edits are overwritten). Safety: libvirt `onShutdown = "shutdown"` (no managedsave), guest S3/S4 disabled, prepare hook refuses to start if a passed disk is mounted, disks hidden from udisks. GPU passthrough + Looking Glass: `gpu.devices`/`gpu.ids` bind the GPU (RTX 4060) to vfio-pci at boot (VM-only; host display must be on the iGPU), `lookingGlass.enable` adds kvmfr (`/dev/kvmfr0`) IVSHMEM, SPICE on `spicePort` for input/audio, and `/etc/looking-glass-client.ini`. Windows-side prerequisites are listed in the module header
- **`modules/skk/`**: SKK input (`services.skk.enable`): fcitx5-skk (dictionary list baked into the package) + local skkserv `yaskkserv2` on 127.0.0.1:1178 serving `dictionaries`, with Google CGI API for Japanese Input (`google` = `notfound` default / `first` / `last` / `disable`). `libskk-skkserv.patch` adds reconnection and >4096-byte responses to libskk's skkserv client. `libskk-backspace.patch` makes BackSpace in ▼ go to the previous candidate. `fcitx5-skk-passthrough.patch` passes latin-mode characters as key events and adds `PassThroughPrefixKey` (that key and the next one bypass SKK; `Control+q` in `configuration.nix`). `rules/StickyShift` (bundled into libskk) makes `;` a sticky shift; selected by `Rule` in `configuration.nix`
- **`modules/claunch/`**: CLaunch-like launcher + quick settings panel (`programs.claunch.enable`; GTK3 override-redirect windows, resident, started from sessionCommands). `claunch` / `claunch panel`; `claunch add <path>` (yazi: `c l`); the + button lists installed apps (stored by desktop ID as `app:<id>`). qtile and i3 bind Super+A and the bar gear to the panel. Terminal apps open through dotfiles `~/.local/bin/herdr-run`. Items live in `~/.config/claunch/items.json` (not managed by Nix, edited from the UI). `mouseChord.device` (set in `local.nix`): left-hold + right-click opens the launcher via `mouse-chord.c`, which grabs the evdev mouse and re-emits it through uinput (stopping `mouse-chord.service` restores direct input). Monitor brightness uses ddcutil (`hardware.i2c`)
- **`modules/wine/`**: Wine for ukagaka/SSP (`programs.wineSetup.enable`): installs wine (wrapped, see `x11Shim`) + winetricks and, via a Home Manager activation step, ensures `~/.wine` registry values (skipped when `~/.wine` does not exist yet; applied on the next switch; disabling an option does not remove its values). `virtualDesktop` (default on, prefix-wide, all sessions): `Explorer\Desktop` = `name` ("SSP"), `Explorer\Desktops\<name>` and `Desktops\Default` = `size` (win32u always takes the initial virtual-desktop mode from `Default`, and non-standard sizes are only selectable if they are the initial one), `Desktops\<name>\EnableShell=1` (taskbar; SSP's tray icon when iconified), `Control Panel\Colors\Background`. All SSP windows live in one window "SSP - Wine デスクトップ" (app-id `explorer.exe`); its resolution is fixed and does not follow the window, so dotfiles niri `config.kdl` fixes the column width to 1256 and `size` (1256x1347) matches the main monitor's half-width tile minus the 25px title bar. Unnested SSP on niri is broken (xwayland-satellite turns some unmanaged windows into decorated floating toplevels); a Xephyr-based nesting was tried and dropped (no WM inside → tray window hidden under SSP windows; needed clipboard/IME bridging). `x11Shim` (default on) is an LD_PRELOAD (`x11shim.c`) with two winex11 fixes. (1) SSP's animated layered windows (e.g. a candlestick) flickered with half-drawn frames because winex11 uses the MIT-SHM image memory as the window surface and does not wait for the X server to read it after `XShmPutImage`, so the next `UpdateLayeredWindow` (clear to black, then blend) overwrote it mid-copy; it calls `XSync` after each `XShmPutImage`. (2) The virtual desktop window is created without a background, so when a ghost changed pose and its XShape mask shrank, the old pixels stayed until explorer.exe repainted (up to ~160 ms); it sets the window background to `virtualDesktop.background` (passed as `WINE_DESKTOP_BACKGROUND`) in `XCreateWindow`, so the X server fills the area at once. The shim is added by wrapping `bin/wine` (`LD_PRELOAD` holds only the file name and `LD_LIBRARY_PATH` lists the 32-bit and 64-bit builds, so ld.so silently skips the wrong class). An LD_PRELOAD instead of a Wine patch keeps the binary cache. Inside the virtual desktop the per-pixel alpha is not composited (the X server composites the implicitly redirected ARGB children with Src), so transparency comes only from the per-frame XShape bounding mask, which must stay. `unmanagedWindows` (`X11 Driver\Managed=N`) stays for the non-virtual-desktop case (qtile-managed SSP windows raced with Wine over minimize/restore; refocusing handled by dotfiles `qtile/foreign_focus.py`)
- **`modules/file-manager.nix`**: Thunar as the default file manager (`services.fileManager.enable`) with gvfs / tumbler; no automounting
- **`pkgs/`**: Custom package definitions including:
  - `breeze-cursor-theme.nix`: BreezeX cursor theme
  - `xrdp.nix`: Custom XRDP service module for remote desktop access
  - `yaskkserv2/default.nix`: SKK dictionary server (not in nixpkgs)
  - `tmux-sixel/default.nix`: Enhanced tmux with sixel image support
- **`flakes/neovim/`**: Separate Neovim configuration as a flake with overlay integration

## Configuration Patterns

### NixOS Conventions Used
- **Flakes Architecture**: Uses experimental flakes feature with nixpkgs-unstable input and Home Manager integration
- User variables defined with let bindings at configuration top (`user1 = "applepie"`)  
- Packages organized by functional categories (essential, development, desktop, entertainment)
- Custom modules imported via `imports = [ ./modules/mic-denoise.nix ./pkgs/xrdp.nix ]`
- Module overlays for custom packages (Neovim flake overlay)
- Home Manager integrated as NixOS module for user-specific configurations
- Version pinning for stability (system.stateVersion = "25.05")
- Explicit unfree package allowance enabled

### Development Environment
- **Languages**: Go, Deno, Rust (via rustup), with mise for environment management
- **Editors**: Neovim, Vim with extensive plugin ecosystem
- **Terminal**: herdr-desktop (`herdr-app`) as primary terminal
- **Shell Tools**: fzf, ripgrep, ghq, lazygit, gh CLI
- **Japanese Input**: fcitx5 with SKK and Mozc input methods

### Audio System Architecture
- PipeWire-based audio; microphone: Shure MV6 (USB, mono)
- Noise suppression via PipeWire filter-chain + DeepFilterNet LADSPA (`modules/mic-denoise.nix`); apps such as Discord use the default source with their own noise suppression off

## System Characteristics

### Hardware Configuration
- AMD CPU with NVME storage
- GRUB bootloader with OS prober enabled (/dev/sda)
- Network interface auto-configured via NetworkManager
- Asia/Tokyo timezone with Japanese locale
- Xbox controller support (xpadneo)
- Bluetooth enabled with experimental features

### Desktop Environment
- Window managers: i3 and awesome (awesome as default)  
- LightDM display manager with XRDP remote desktop support
- Applications: Firefox, Discord, Steam, Spotify, AzPainter, Anki
- Cursor theme: Custom BreezeX implementation
- Wine/PlayOnLinux for Windows compatibility

## Development Workflow

1. Edit configuration files (mainly `configuration.nix` or flake inputs)
2. Test changes with `sudo nixos-rebuild test --flake path:/etc/nixos#nixos`
3. Apply with `sudo nixos-rebuild switch --flake path:/etc/nixos#nixos` when satisfied
4. Update flake inputs when needed with `nix flake update`
5. Commit changes to git with simple messages ("periodic commit" pattern observed)
6. Push to remote repository

## Important Notes

- **Flakes-based system**: Uses experimental flakes features for reproducible builds
- This system uses bilingual comments (English/Japanese)  
- Experimental Nix features (flakes, nix-command) are enabled
- Firewall is enabled with ping allowed, XRDP ports open
- System includes gaming setup (Steam) and creative tools
- Custom packages follow proper Nix expression patterns with full metadata
- GRUB bootloader configured for /dev/sda with OS prober for dual-boot compatibility
- System includes remote desktop access via XRDP service
