# デュアルブートしている実機の Windows を、同じディスクのまま libvirt/QEMU で起動するモジュール
#
# Windows 側の前提:
#   - 高速スタートアップと休止状態を無効にする (powercfg /h off)。休止したままの NTFS を別環境で触ると壊れる
#   - BitLocker は無効 (有効なら VM 起動時に回復キーを求められる)
#   - 渡し方に応じたドライバが起動時に読み込まれる (Start=0) こと。virtio ドライバは要らない
#       pciDevices (NVMe コントローラを VFIO でそのまま渡す) → stornvme
#       disks (ブロックデバイスを SATA として渡す)          → storahci
#   - Hyper-V / VBS が有効なら入れ子の仮想化が要る (下で SVM を渡している)
#   - VM と実機を行き来するときは、必ず Windows のシャットダウンで止める
#
# 渡すデバイスは機種ごとに違うので、git 管理外の local.nix で指定する。
#
# 例 (local.nix):
#   services.physicalWindowsVM = {
#     enable = true;
#     # NVMe を PCI デバイスごと渡す (速い。NVMe が単独の IOMMU グループにいること)
#     pciDevices = [ "0000:02:00.0" ];
#     # または、ブロックデバイスとして SATA で渡す
#     # disks = [ "/dev/disk/by-id/nvme-CT2000P3PSSD8_XXXXXXXXXXXX" ];
#   };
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

  # ブロックデバイスを SATA (AHCI) として渡す。Windows 標準の storahci で起動できる
  diskXml = i: path: ''
    <disk type='block' device='disk'>
      <driver name='qemu' type='raw' cache='none' io='native' discard='unmap'/>
      <source dev='${path}'/>
      <target dev='sd${builtins.elemAt letters i}' bus='sata'/>
      ${bootOrder (!bootFromPci && i == 0)}
    </disk>
  '';

  # @UUID@ は define 時に置き換える (cfg.uuid が null ならホストの SMBIOS UUID)
  domainXml = pkgs.writeText "${cfg.name}.xml" ''
    <domain type='kvm'>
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

        <controller type='usb' model='qemu-xhci'/>

        <!-- e1000e は Windows 標準ドライバで動く -->
        <interface type='network'>
          <source network='default'/>
          <model type='e1000e'/>
        </interface>

        <input type='tablet' bus='usb'/>
        <input type='keyboard' bus='usb'/>

        <tpm model='tpm-crb'>
          <backend type='emulator' version='2.0'/>
        </tpm>

        <graphics type='spice' autoport='yes'>
          <listen type='address' address='127.0.0.1'/>
        </graphics>
        <video>
          <model type='vga'/>
        </video>
      </devices>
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
        ブロックデバイスとして SATA で VM に渡すディスク (by-id のパス、-partN の付かないもの)。
        pciDevices が空なら先頭のディスクから起動する。udisks の自動マウント対象から外す。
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

    cores = lib.mkOption {
      type = lib.types.ints.positive;
      default = 4;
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
    };
    programs.virt-manager.enable = true;
    users.users = lib.mkIf (cfg.user != null) {
      ${cfg.user}.extraGroups = [ "libvirtd" ];
    };

    # AMD の入れ子の仮想化 (kvm_amd は既定で有効だが明示しておく)
    boot.extraModprobeConfig = "options kvm_amd nested=1";

    # VM に渡すディスクを udisks (ファイルマネージャーの自動マウント) から隠す
    services.udev.extraRules =
      lib.concatMapStrings (addr: ''
        SUBSYSTEM=="block", KERNELS=="${addr}", ENV{UDISKS_IGNORE}="1", ENV{UDISKS_AUTO}="0"
      '') cfg.pciDevices
      + lib.concatMapStrings (path: ''
        SUBSYSTEM=="block", ENV{ID_SERIAL}=="${serialOf path}*", ENV{UDISKS_IGNORE}="1", ENV{UDISKS_AUTO}="0"
      '') cfg.disks;

    # PCI パススルー用。libvirt も必要なら読み込むが、先に読み込んでおく
    boot.kernelModules = lib.mkIf (cfg.pciDevices != [ ]) [ "vfio-pci" ];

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
