# デュアルブートしている実機の Windows を、同じディスクのまま libvirt/QEMU で起動するモジュール
#
# Windows 側の前提:
#   - 高速スタートアップと休止状態を無効にする (powercfg /h off)。休止したままの NTFS を別環境で触ると壊れる
#   - BitLocker は無効 (有効なら VM 起動時に回復キーを求められる)
#   - 渡し方に応じたドライバが起動時に読み込まれる (Start=0) こと。virtio ドライバは要らない
#       pciDevices (NVMe コントローラを VFIO でそのまま渡す)        → stornvme
#       disks + diskBus = "nvme" (エミュレートした NVMe として渡す) → stornvme
#       disks + diskBus = "sata" (SATA として渡す)                  → storahci
#   - 実機と VM で起動ディスクのドライバを揃えること。Windows は起動に使われなかった起動用ドライバに
#     Services\<driver>\StartOverride (0 = 3) を付けて手動起動に落とす。実機が NVMe なのに VM で SATA を
#     使うと stornvme が落とされ、実機が INACCESSIBLE_BOOT_DEVICE (0x7B) で起動しなくなる。
#     直すには回復環境のコマンドプロンプトで reg load して StartOverride キーを消す
#   - Hyper-V / VBS が有効なら入れ子の仮想化が要る (下で SVM を渡している)
#   - VM と実機を行き来するときは、必ず Windows のシャットダウンで止める
#   - Looking Glass を使うなら Looking Glass Host (クライアントと同じ版、B7) と IVSHMEM ドライバ (virtio-win) を入れる
#
# 渡すデバイスは機種ごとに違うので、git 管理外の local.nix で指定する。
#
# 例 (local.nix):
#   services.physicalWindowsVM = {
#     enable = true;
#     # NVMe を PCI デバイスごと渡す (速い。NVMe が単独の IOMMU グループにいること)
#     pciDevices = [ "0000:02:00.0" ];
#     # または、ブロックデバイスとして渡す (既定でエミュレートした NVMe として見せる)
#     # disks = [ "/dev/disk/by-id/nvme-CT2000P3PSSD8_XXXXXXXXXXXX" ];
#   };
#
# GPU パススルー + Looking Glass (gpu.*, lookingGlass.*):
#   gpu.devices の GPU は起動時から vfio-pci に割り当てて VM 専用にする (ホストでは使えない)。
#   ホストの画面は別の GPU (iGPU など) に繋いだモニタに出すこと。VM の画面は looking-glass-client で見る
#   (ホスト側に戻るキーは lookingGlass.escapeKey)。共有メモリは kvmfr (/dev/kvmfr0)。
#   例 (local.nix):
#     gpu.devices = [ "0000:01:00.0" "0000:01:00.1" ];   # GPU とその HDMI オーディオ (同じ IOMMU グループ全部)
#     gpu.ids = [ "10de:2882" "10de:22be" ];             # vfio-pci.ids に渡す vendor:device
#     gpu.hostXBusId = "PCI:17:0:0";                     # ホストの X が使う iGPU (0000:11:00.0)
#     lookingGlass.enable = true;
#
# 使い方: virt-manager で「win11-physical」を開く (または virsh -c qemu:///system start win11-physical)。
# ドメインは起動のたびに physical-windows-vm-define.service が XML から定義し直すので、
# virt-manager で変えた設定は次の nixos-rebuild / 再起動で元に戻る。恒久的な変更はこのファイルで行う。
{ config, lib, pkgs, ... }:

let
  cfg = config.services.physicalWindowsVM;

  letters = lib.stringToCharacters "abcdefghijklmnopqrstuvwxyz";

  # 起動するのは pciDevices の先頭、なければ disks の先頭
  bootFromPci = cfg.pciDevices != [ ];
  bootOrder = isFirst: lib.optionalString isFirst "<boot order='1'/>";

  # PCI デバイスを VFIO でそのまま渡す。managed='yes' なので、起動時に libvirt がホストのドライバ
  # (nvme) から vfio-pci に付け替え、停止時に戻す
  hostdevXml = i: addr:
    let m = builtins.match "([0-9a-f]{4}):([0-9a-f]{2}):([0-9a-f]{2})\\.([0-7])" addr;
    in ''
      <hostdev mode='subsystem' type='pci' managed='yes'>
        <source>
          <address domain='0x${builtins.elemAt m 0}' bus='0x${builtins.elemAt m 1}' slot='0x${builtins.elemAt m 2}' function='0x${builtins.elemAt m 3}'/>
        </source>
        ${bootOrder (bootFromPci && i == 0)}
      </hostdev>
    '';

  # ブロックデバイスを NVMe (stornvme) か SATA (storahci) として渡す
  diskTarget = i:
    if cfg.diskBus == "nvme"
    then "<target dev='nvme${toString i}n1' bus='nvme'/>"
    else "<target dev='sd${builtins.elemAt letters i}' bus='sata'/>";
  # エミュレートした NVMe コントローラ (nvme<i>n1 はコントローラ i の名前空間 1)。シリアルは必須
  nvmeControllerXml = i: _: ''
    <controller type='nvme' index='${toString i}'>
      <serial>physwinvm${toString i}</serial>
    </controller>
  '';
  diskXml = i: path: ''
    <disk type='block' device='disk'>
      <driver name='qemu' type='raw' cache='none' io='native' discard='unmap'/>
      <source dev='${path}'/>
      ${diskTarget i}
      ${bootOrder (!bootFromPci && i == 0)}
    </disk>
  '';

  # @UUID@ は define 時に置き換える (cfg.uuid が null ならホストの SMBIOS UUID)
  domainXml = pkgs.writeText "${cfg.name}.xml" ''
    <domain type='kvm' xmlns:qemu='http://libvirt.org/schemas/domain/qemu/1.0'>
      <name>${cfg.name}</name>
      <uuid>@UUID@</uuid>
      <memory unit='GiB'>${toString cfg.memoryGiB}</memory>
      <vcpu>${toString (cfg.cores * 2)}</vcpu>

      <os firmware='efi'>
        <type arch='x86_64' machine='q35'>hvm</type>
        <smbios mode='host'/>
      </os>

      <features>
        <acpi/>
        <apic/>
        <hyperv mode='passthrough'/>
      </features>

      <!-- Windows 側で Hyper-V / VBS が有効なので SVM を渡す (入れ子の仮想化) -->
      <cpu mode='host-passthrough' check='none' migratable='off'>
        <topology sockets='1' dies='1' cores='${toString cfg.cores}' threads='2'/>
        <feature policy='require' name='svm'/>
      </cpu>

      <!-- Windows は RTC を現地時刻として読む (RealTimeIsUniversal 未設定) -->
      <clock offset='localtime'>
        <timer name='rtc' tickpolicy='catchup'/>
        <timer name='pit' tickpolicy='delay'/>
        <timer name='hpet' present='no'/>
        <timer name='hypervclock' present='yes'/>
      </clock>

      <on_poweroff>destroy</on_poweroff>
      <on_reboot>restart</on_reboot>
      <on_crash>destroy</on_crash>

      <!-- VM の中でのスリープ・休止状態を禁止する。休止したままの NTFS を実機で起動すると壊れる -->
      <pm>
        <suspend-to-mem enabled='no'/>
        <suspend-to-disk enabled='no'/>
      </pm>

      <devices>
        ${lib.concatStrings (lib.imap0 hostdevXml cfg.pciDevices)}
        ${lib.concatStrings (lib.imap0 diskXml cfg.disks)}
        ${lib.optionalString (cfg.diskBus == "nvme") (lib.concatStrings (lib.imap0 nvmeControllerXml cfg.disks))}
        ${lib.concatMapStrings gpuHostdevXml cfg.gpu.devices}

        <controller type='usb' model='qemu-xhci'/>

        <!-- e1000e は Windows 標準ドライバで動く -->
        <interface type='network'>
          <source network='default'/>
          <model type='e1000e'/>
        </interface>

        ${lib.optionalString (!lg.enable) "<input type='tablet' bus='usb'/>"}
        <!-- Looking Glass は SPICE で相対マウスを送るので tablet は外す (PS/2 マウスは q35 が暗黙に持つ) -->
        <input type='keyboard' bus='usb'/>

        <tpm model='tpm-crb'>
          <backend type='emulator' version='2.0'/>
        </tpm>

        ${if lg.enable then ''
          <!-- Looking Glass の入力・クリップボード・音声は SPICE 経由 (画面は IVSHMEM) -->
          <graphics type='spice' port='${toString lg.spicePort}' autoport='no'>
            <listen type='address' address='127.0.0.1'/>
          </graphics>
          <channel type='spicevmc'>
            <target type='virtio' name='com.redhat.spice.0'/>
          </channel>
          <sound model='ich9'>
            <audio id='1'/>
          </sound>
          <audio id='1' type='spice'/>
        '' else ''
          <graphics type='spice' autoport='yes'>
            <listen type='address' address='127.0.0.1'/>
          </graphics>
        ''}
        <!-- GPU を渡すなら画面はその GPU が出すので、エミュレートした VGA は付けない -->
        <video>
          <model type='${if gpuEnabled then "none" else "vga"}'/>
        </video>
        <memballoon model='none'/>
      </devices>
      ${lib.optionalString lg.enable lgCommandline}
    </domain>
  '';

  # 起動前の安全確認: VM に渡すディスクのどれかがホストでマウント (または swap) されていたら起動を止める。
  # prepare フックは libvirt が PCI デバイスを vfio-pci に付け替える前に呼ばれるので、
  # pciDevices の NVMe もまだホストのブロックデバイスとして見えている
  prepareHook = pkgs.writeShellScript "physical-windows-vm-prepare" ''
    [ "$1" = ${lib.escapeShellArg cfg.name} ] && [ "$2" = prepare ] || exit 0
    disks=(${lib.escapeShellArgs cfg.disks})
    for addr in ${lib.escapeShellArgs cfg.pciDevices}; do
      dev=/sys/bus/pci/devices/$addr
      if [ ! -e "$dev" ]; then
        echo "physical-windows-vm: PCI デバイス $addr が見つからない" >&2
        exit 1
      fi
      # NVMe コントローラ配下のブロックデバイス (nvme0n1 など)。vfio-pci に付いたままなら空
      for blk in "$dev"/nvme/nvme*/nvme*n*; do
        [ -e "$blk/dev" ] && disks+=("/dev/''${blk##*/}")
      done
    done
    for disk in "''${disks[@]}"; do
      if [ ! -b "$disk" ]; then
        echo "physical-windows-vm: $disk が見つからない" >&2
        exit 1
      fi
      mounted=$(${pkgs.util-linux}/bin/lsblk -nro MOUNTPOINTS "$disk" | ${pkgs.gnugrep}/bin/grep -v '^$' || true)
      if [ -n "$mounted" ]; then
        echo "physical-windows-vm: $disk のパーティションがホストでマウントされている: $mounted" >&2
        exit 1
      fi
    done
  '';

  # by-id 名は "<バス>-<ID_SERIAL>" なので、先頭の "<バス>-" を外して udev の ID_SERIAL と照合する
  # (NVMe は ID_SERIAL の末尾に名前空間の "_1" が付くことがあるので前方一致にする)
  gpuEnabled = cfg.gpu.devices != [ ];
  lg = cfg.lookingGlass;

  # VM 専用 GPU。起動時から vfio-pci に付いているので、managed='yes' でも付け替えは起きない
  gpuHostdevXml = addr:
    let m = builtins.match "([0-9a-f]{4}):([0-9a-f]{2}):([0-9a-f]{2})\\.([0-7])" addr;
    in ''
      <hostdev mode='subsystem' type='pci' managed='yes'>
        <source>
          <address domain='0x${builtins.elemAt m 0}' bus='0x${builtins.elemAt m 1}' slot='0x${builtins.elemAt m 2}' function='0x${builtins.elemAt m 3}'/>
        </source>
      </hostdev>
    '';

  # Looking Glass のフレームバッファ (IVSHMEM)。libvirt が -device を JSON で渡すので、こちらも JSON で書く
  lgCommandline = ''
    <qemu:commandline>
      <qemu:arg value='-object'/>
      <qemu:arg value='{"qom-type":"memory-backend-file","id":"looking-glass","mem-path":"/dev/kvmfr0","size":${toString (lg.sizeMiB * 1024 * 1024)},"share":true}'/>
      <qemu:arg value='-device'/>
      <qemu:arg value='{"driver":"ivshmem-plain","id":"shmem0","memdev":"looking-glass"}'/>
    </qemu:commandline>
  '';

  # looking-glass-client はまず /etc/looking-glass-client.ini を読む
  lgClientIni = lib.generators.toINI { } {
    app.shmFile = "/dev/kvmfr0";
    input.escapeKey = lg.escapeKey;
    spice = {
      host = "127.0.0.1";
      port = lg.spicePort;
    };
  };

  serialOf = path: lib.concatStringsSep "-" (lib.drop 1 (lib.splitString "-" (baseNameOf path)));
in
{
  options.services.physicalWindowsVM = {
    enable = lib.mkEnableOption "実機の Windows を libvirt の VM として起動する";

    name = lib.mkOption {
      type = lib.types.str;
      default = "win11-physical";
      description = "libvirt のドメイン名";
    };

    user = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "libvirtd グループに入れるユーザー";
    };

    pciDevices = lib.mkOption {
      type = lib.types.listOf (lib.types.strMatching "[0-9a-f]{4}:[0-9a-f]{2}:[0-9a-f]{2}\\.[0-7]");
      default = [ ];
      example = [ "0000:02:00.0" ];
      description = ''
        VFIO で VM にそのまま渡す PCI デバイス (lspci -D のアドレス)。NVMe コントローラを想定。
        空でなければ先頭のデバイスから起動する。配下のディスクは udisks の自動マウント対象から外す。
        デバイスは単独の IOMMU グループにいること (/sys/kernel/iommu_groups で確認)。
      '';
    };

    disks = lib.mkOption {
      type = lib.types.listOf (lib.types.strMatching "/dev/disk/by-id/[^/]+");
      default = [ ];
      example = [ "/dev/disk/by-id/nvme-CT2000P3PSSD8_XXXXXXXXXXXX" ];
      description = ''
        ブロックデバイスとして VM に渡すディスク (by-id のパス、-partN の付かないもの)。見せ方は diskBus。
        pciDevices が空なら先頭のディスクから起動する。udisks の自動マウント対象から外す。
      '';
    };

    diskBus = lib.mkOption {
      type = lib.types.enum [ "nvme" "sata" ];
      default = "nvme";
      description = ''
        disks をどのバスで見せるか。実機の起動ディスクと同じ種類にすること (ヘッダーの StartOverride の説明を参照)。
        実機が NVMe なら "nvme" (エミュレートした NVMe コントローラ、Windows 標準の stornvme で動く)。
      '';
    };

    uuid = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = ''
        ドメインの UUID (SMBIOS の System UUID として Windows に見える)。
        null ならホストの /sys/class/dmi/id/product_uuid を使う (ライセンス認証対策で実機と揃える)。
      '';
    };

    memoryGiB = lib.mkOption {
      type = lib.types.ints.positive;
      default = 16;
      description = "メモリ (GiB)";
    };

    gpu = {
      devices = lib.mkOption {
        type = lib.types.listOf (lib.types.strMatching "[0-9a-f]{4}:[0-9a-f]{2}:[0-9a-f]{2}\\.[0-7]");
        default = [ ];
        example = [ "0000:01:00.0" "0000:01:00.1" ];
        description = ''
          VM 専用にする GPU の PCI アドレス (HDMI オーディオなど同じ IOMMU グループのデバイスも全部)。
          起動時から vfio-pci に割り当てるので、ホストでは使えない。
        '';
      };

      ids = lib.mkOption {
        type = lib.types.listOf (lib.types.strMatching "[0-9a-f]{4}:[0-9a-f]{4}");
        default = [ ];
        example = [ "10de:2882" "10de:22be" ];
        description = ''
          gpu.devices の vendor:device ID (cat /sys/bus/pci/devices/<addr>/{vendor,device})。
          vfio-pci.ids に渡すので、同じ ID のデバイスはすべて vfio-pci に付く。
        '';
      };

      hostXBusId = lib.mkOption {
        type = lib.types.nullOr (lib.types.strMatching "PCI:[0-9]+:[0-9]+:[0-9]+");
        default = null;
        example = "PCI:17:0:0";
        description = ''
          ホストの X が使う GPU の BusID (10 進。0000:11:00.0 なら "PCI:17:0:0")。
          BIOS の主 GPU (boot_vga=1) が VM 専用の GPU だと、X はそれを選んで
          "Cannot run in framebuffer mode" で起動に失敗するので、ホスト側の GPU を明示する。
        '';
      };
    };

    lookingGlass = {
      enable = lib.mkEnableOption "Looking Glass (kvmfr の共有メモリで VM の画面をホストのウインドウに出す)";

      sizeMiB = lib.mkOption {
        type = lib.types.ints.positive;
        default = 64;
        description = ''
          共有メモリの大きさ (MiB)。幅 × 高さ × 4 × 2 バイト + 10 MiB を 2 のべき乗に切り上げる
          (2560x1440 SDR なら 64、4K なら 128。HDR は倍)。
        '';
      };

      escapeKey = lib.mkOption {
        type = lib.types.str;
        default = "KEY_SCROLLLOCK";
        example = "KEY_RIGHTALT";
        description = ''
          入力の取り込み・解放と、ショートカット (<キー> + D で統計表示など) に使うキー。
          Linux の入力イベント名 (KEY_*)。Looking Glass の既定は ScrollLock
        '';
      };

      spicePort = lib.mkOption {
        type = lib.types.port;
        default = 5900;
        description = "Looking Glass が入力・音声に使う SPICE のポート (127.0.0.1 で待つ)";
      };
    };

    cores = lib.mkOption {
      type = lib.types.ints.positive;
      default = 6;
      description = "CPU コア数 (1 コア 2 スレッドで渡すので vCPU はこの 2 倍)";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = cfg.pciDevices != [ ] || cfg.disks != [ ];
        message = "services.physicalWindowsVM.pciDevices か disks に起動ディスクを指定すること";
      }
      {
        assertion = builtins.length cfg.disks <= builtins.length letters;
        message = "services.physicalWindowsVM.disks が多すぎる";
      }
      {
        assertion = gpuEnabled -> cfg.gpu.ids != [ ];
        message = "services.physicalWindowsVM.gpu.ids に gpu.devices の vendor:device を書くこと";
      }
      {
        assertion = lg.enable -> (gpuEnabled && cfg.user != null);
        message = "services.physicalWindowsVM.lookingGlass には gpu.devices と user が要る";
      }
      {
        assertion = gpuEnabled -> !config.hardware.nvidia.enabled;
        message = "VM 専用の GPU があるときは NVIDIA ドライバ (hardware.nvidiaGpu) を有効にしない";
      }
    ];

    virtualisation.libvirtd = {
      enable = true;
      qemu.swtpm.enable = true; # 起動には要らないが Windows 11 の要件チェック用
      # 既定の onShutdown = "suspend" はホスト停止時に managedsave する。
      # 保存状態のまま実機の Windows を起動すると壊れるので、必ずゲストをシャットダウンさせる
      onShutdown = "shutdown";
      onBoot = "ignore";
      shutdownTimeout = 300;
      hooks.qemu."physical-windows-vm-prepare" = prepareHook;
      # QEMU が /dev/kvmfr0 を開けるよう cgroup の許可リストに足す (残りは libvirt の既定値)。
      # namespaces = [] (NixOS の既定) なので QEMU にもホストの /dev が見える
      qemu.verbatimConfig = lib.mkIf lg.enable ''
        namespaces = []
        cgroup_device_acl = [
          "/dev/null", "/dev/full", "/dev/zero",
          "/dev/random", "/dev/urandom",
          "/dev/ptmx", "/dev/kvm", "/dev/userfaultfd",
          "/dev/kvmfr0"
        ]
      '';
    };
    programs.virt-manager.enable = true;
    users.users = lib.mkIf (cfg.user != null) {
      ${cfg.user}.extraGroups = [ "libvirtd" ];
    };

    # AMD の入れ子の仮想化 (kvm_amd は既定で有効だが明示しておく)
    boot.extraModprobeConfig = ''
      options kvm_amd nested=1
    '' + lib.optionalString gpuEnabled ''
      softdep nouveau pre: vfio-pci
      softdep nvidia pre: vfio-pci
      softdep snd_hda_intel pre: vfio-pci
    '' + lib.optionalString lg.enable ''
      options kvmfr static_size_mb=${toString lg.sizeMiB}
    '';

    # VM に渡すディスクを udisks (ファイルマネージャーの自動マウント) から隠す
    services.udev.extraRules =
      lib.concatMapStrings (addr: ''
        SUBSYSTEM=="block", KERNELS=="${addr}", ENV{UDISKS_IGNORE}="1", ENV{UDISKS_AUTO}="0"
      '') cfg.pciDevices
      + lib.concatMapStrings (path: ''
        SUBSYSTEM=="block", ENV{ID_SERIAL}=="${serialOf path}*", ENV{UDISKS_IGNORE}="1", ENV{UDISKS_AUTO}="0"
      '') cfg.disks
      # kvmfr: ユーザー (looking-glass-client) と QEMU (qemu-libvirtd) の両方が開く
      + lib.optionalString lg.enable ''
        SUBSYSTEM=="kvmfr", KERNEL=="kvmfr0", OWNER="${cfg.user}", GROUP="qemu-libvirtd", MODE="0660"
      '';

    # PCI パススルー用。libvirt も必要なら読み込むが、先に読み込んでおく
    boot.kernelModules = lib.optional (cfg.pciDevices != [ ]) "vfio-pci"
      ++ lib.optional lg.enable "kvmfr";

    # VM 専用 GPU: initrd で vfio-pci を読み込み、GPU のドライバより先に ID で掴ませる
    boot.initrd.kernelModules = lib.mkIf gpuEnabled [ "vfio_pci" "vfio" "vfio_iommu_type1" ];
    boot.kernelParams = lib.mkIf gpuEnabled [ "vfio-pci.ids=${lib.concatStringsSep "," cfg.gpu.ids}" ];

    # ホストの X は modesetting で、指定した GPU だけを使う (fbdev は BusID を持てないので外す)
    services.xserver = lib.mkIf (cfg.gpu.hostXBusId != null) {
      videoDrivers = lib.mkDefault [ "modesetting" ];
      deviceSection = ''
        BusID "${cfg.gpu.hostXBusId}"
      '';
    };

    boot.extraModulePackages = lib.mkIf lg.enable [ config.boot.kernelPackages.kvmfr ];
    environment.systemPackages = lib.mkIf lg.enable [ pkgs.looking-glass-client ];
    environment.etc."looking-glass-client.ini" = lib.mkIf lg.enable { text = lgClientIni; };

    # ドメインと default ネットワークを宣言どおりに定義する
    systemd.services.physical-windows-vm-define = {
      description = "Define libvirt domain ${cfg.name}";
      after = [ "libvirtd.service" ];
      requires = [ "libvirtd.service" ];
      wantedBy = [ "multi-user.target" ];
      restartTriggers = [ domainXml ];
      path = [ config.virtualisation.libvirtd.package pkgs.gnused ];
      environment.LIBVIRT_DEFAULT_URI = "qemu:///system";
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
      };
      script = ''
        uuid=${if cfg.uuid != null then lib.escapeShellArg cfg.uuid else "$(cat /sys/class/dmi/id/product_uuid)"}
        xml=$(mktemp)
        trap 'rm -f "$xml"' EXIT
        sed "s/@UUID@/$uuid/" ${domainXml} > "$xml"
        virsh define "$xml"

        # default ネットワーク (NAT, virbr0) は libvirt が初回に作る。自動起動にして起動しておく
        if virsh net-info default >/dev/null 2>&1; then
          virsh net-autostart default
          virsh net-start default 2>/dev/null || true
        fi
      '';
    };
  };
}
