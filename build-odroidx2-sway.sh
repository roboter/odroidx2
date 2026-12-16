#!/bin/bash
# Build ODROID-X2 (Exynos4412) Debian 12 Bookworm + Sway + Embeetle IDE image
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
MKUDOO_DIR="$(cd "$SCRIPT_DIR/../mkudoobuntu" && pwd)"

echo "Building ODROID-X2 Bookworm Sway + Embeetle image..."
docker run --rm -i --privileged \
  -v "$SCRIPT_DIR:/work" \
  -v "$MKUDOO_DIR/tools/out:/embeetle-assets:ro" \
  -v odroidx2-linux612:/ksrc \
  -w /work \
  debian:bookworm bash -s << 'DOCKER_EOF'
    set -euo pipefail
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -qq
    apt-get install -y -qq --no-install-recommends \
      debootstrap qemu-user-static binfmt-support rsync parted dosfstools \
      git make bc bison flex kmod cpio xz-utils python3 libssl-dev \
      device-tree-compiler u-boot-tools gcc libc6-dev gcc-arm-linux-gnueabihf \
      ca-certificates wget curl p7zip-full

    # 1. Extract U-Boot + Exynos4412 bootloaders from Armbian deb
    rm -rf /tmp/uboot-deb && mkdir -p /tmp/uboot-deb
    dpkg-deb -x /work/output/debs/linux-u-boot-odroidx2-current_*.deb /tmp/uboot-deb
    UBOOT_DIR=$(find /tmp/uboot-deb/usr/lib -maxdepth 1 -type d -name "linux-u-boot-*" | head -n1)
    echo "Using U-Boot from: $UBOOT_DIR"

    # 2. Build Linux 6.12 LTS (exynos_defconfig)
    if [ ! -d /ksrc/linux-6.12/.git ]; then
      git clone --depth 1 --branch linux-6.12.y https://git.kernel.org/pub/scm/linux/kernel/git/stable/linux.git /ksrc/linux-6.12
    fi
    cd /ksrc/linux-6.12
    # Route HDMI audio TX widget on ODROID-X/X2 (card->fully_routed = true in odroid.c)
    if ! grep -q '"HDMI"' arch/arm/boot/dts/samsung/exynos4412-odroidx.dts; then
      sed -i 's|"Microphone", "DMIC";|"Microphone", "DMIC",\n\t\t"Line", "HDMI";|' arch/arm/boot/dts/samsung/exynos4412-odroidx.dts
      sed -i 's|"Mic Jack", "MICBIAS";|"Mic Jack", "MICBIAS",\n\t\t\t"HDMI", "TX";|' arch/arm/boot/dts/samsung/exynos4412-odroidx.dts
    fi
    make ARCH=arm CROSS_COMPILE=arm-linux-gnueabihf- exynos_defconfig
    ./scripts/config --module CONFIG_USB_SERIAL --enable CONFIG_USB_SERIAL_GENERIC --module CONFIG_USB_SERIAL_CH341 --module CONFIG_USB_SERIAL_FTDI_SIO --module CONFIG_USB_SERIAL_CP210X --module CONFIG_USB_SERIAL_PL2303
    make ARCH=arm CROSS_COMPILE=arm-linux-gnueabihf- olddefconfig
    make -j$(nproc) ARCH=arm CROSS_COMPILE=arm-linux-gnueabihf- zImage dtbs modules
    rm -rf /tmp/kout && mkdir -p /tmp/kout/modules
    cp arch/arm/boot/zImage /tmp/kout/zImage
    cp arch/arm/boot/dts/samsung/exynos4412-odroidx2.dtb /tmp/kout/exynos4412-odroidx2.dtb
    make ARCH=arm CROSS_COMPILE=arm-linux-gnueabihf- INSTALL_MOD_PATH=/tmp/kout/modules modules_install

    # 3. Debootstrap Debian 12 Bookworm armhf
    ROOTFS=/tmp/rootfs-odroidx2
    rm -rf "$ROOTFS"
    debootstrap --arch=armhf --foreign bookworm "$ROOTFS" http://deb.debian.org/debian
    cp /usr/bin/qemu-arm-static "$ROOTFS/usr/bin/"
    chroot "$ROOTFS" /debootstrap/debootstrap --second-stage

    cat > "$ROOTFS/etc/apt/sources.list" << "EOF"
deb http://deb.debian.org/debian bookworm main contrib non-free non-free-firmware
deb http://deb.debian.org/debian bookworm-updates main contrib non-free non-free-firmware
deb http://deb.debian.org/debian-security bookworm-security main contrib non-free non-free-firmware
EOF

    chroot "$ROOTFS" apt-get update -qq
    chroot "$ROOTFS" apt-get install -y -qq --no-install-recommends \
      systemd-sysv udev kmod net-tools iproute2 iputils-ping network-manager avahi-daemon \
      openssh-server sudo locales ca-certificates curl wget git p7zip-full dosfstools parted rsync \
      sway swaybg foot bemenu wayvnc xwayland seatd grim \
      alsa-utils pipewire pipewire-alsa pipewire-pulse wireplumber pavucontrol \
      falkon firefox-esr thunar mc htop neofetch codeblocks geany arduino tcpdump \
      dnsmasq ipxe pxelinux syslinux-common nginx vsftpd rpcbind \
      gcc-arm-none-eabi libnewlib-arm-none-eabi libstdc++-arm-none-eabi-newlib \
      qt6-wayland qt6-qpa-plugins libqt6widgets6 libqt6printsupport6 libqt6svg6 libqt6test6 python3-pip

    # 4. Configure system, user (odroid:odroid), Sway, audio, netboot, and Embeetle
    echo "odroidx2" > "$ROOTFS/etc/hostname"
    chroot "$ROOTFS" useradd -U -m -s /bin/bash -G sudo,dialout,video,render,input,audio,adm,plugdev,netdev odroid || true
    chroot "$ROOTFS" bash -c "echo root:odroid | chpasswd; echo odroid:odroid | chpasswd"

    cp -a /tmp/kout/modules/lib/modules "$ROOTFS/lib/"
    mkdir -p "$ROOTFS/usr/lib/linux-u-boot-odroidx2"
    cp -a "$UBOOT_DIR/." "$ROOTFS/usr/lib/linux-u-boot-odroidx2/"
    cp -a /tmp/uboot-deb/usr/lib/u-boot/platform_install.sh "$ROOTFS/usr/lib/linux-u-boot-odroidx2/"

    cat > "$ROOTFS/etc/fstab" << "EOF"
LABEL=rootfs  /      ext4  defaults,noatime  0  1
LABEL=BOOT    /boot  vfat  defaults          0  2
LABEL=NETBOOT /srv/netboot ext4 defaults,noatime,nofail,x-systemd.device-timeout=5 0 2
EOF

    mkdir -p "$ROOTFS/etc/NetworkManager/system-connections"
    cat > "$ROOTFS/etc/NetworkManager/system-connections/Wired connection 1.nmconnection" << "EOF"
[connection]
id=Wired connection 1
uuid=570ddc5f-e421-3314-94c4-86d743a4bc77
type=ethernet
autoconnect-priority=-999
interface-name=eth0

[ethernet]
cloned-mac-address=02:4F:44:52:4F:01

[ipv4]
address1=192.168.8.146/24,192.168.8.1
dns=192.168.8.1;8.8.8.8;
method=manual

[ipv6]
addr-gen-mode=default
method=auto

[proxy]
EOF
    chmod 600 "$ROOTFS/etc/NetworkManager/system-connections/Wired connection 1.nmconnection"

    # Build unfs3 0.11.0 user-space NFSv3 server (/usr/local/sbin/unfsd)
    git clone --depth 1 --branch unfs3-0.11.0 https://github.com/unfs3/unfs3.git "$ROOTFS/tmp/unfs3"
    chroot "$ROOTFS" bash -c "
      set -euo pipefail
      apt-get install -y -qq --no-install-recommends gcc libc6-dev make flex bison autoconf automake pkg-config libtirpc-dev
      cd /tmp/unfs3
      ./bootstrap || autoreconf -fi
      ./configure --prefix=/usr/local --sbindir=/usr/local/sbin
      make -j\$(nproc)
      install -m 755 unfsd /usr/local/sbin/unfsd
      cd /
      rm -rf /tmp/unfs3
      apt-get purge -y -qq gcc libc6-dev make flex bison autoconf automake pkg-config libtirpc-dev
      apt-get autoremove -y -qq
    "

    cat > "$ROOTFS/etc/systemd/system/unfs3.service" << "EOF"
[Unit]
Description=UNFS3 user-space NFSv3 server
After=network-online.target rpcbind.service srv-netboot.mount
Requires=rpcbind.service
RequiresMountsFor=/srv/netboot/images

[Service]
ExecStart=/usr/local/sbin/unfsd -d -e /etc/exports
Restart=on-failure
RestartSec=3

[Install]
WantedBy=multi-user.target
EOF

    cat > "$ROOTFS/etc/exports" << "EOF"
/srv/netboot/images 192.168.8.0/24(ro,no_root_squash)
EOF

    mkdir -p "$ROOTFS/etc/systemd/system/dnsmasq.service.d"
    cat > "$ROOTFS/etc/systemd/system/dnsmasq.service.d/wait-net.conf" << "EOF"
[Unit]
After=network-online.target srv-netboot.mount
Wants=network-online.target
RequiresMountsFor=/srv/netboot/tftp

[Service]
Restart=on-failure
RestartSec=3
EOF

    mkdir -p "$ROOTFS/etc/dnsmasq.d"
    cat > "$ROOTFS/etc/dnsmasq.d/netboot.conf" << "EOF"
port=0
interface=eth0
bind-interfaces
dhcp-range=192.168.8.100,192.168.8.145,255.255.255.0,12h
dhcp-option=3,192.168.8.1
dhcp-option=6,192.168.8.1
dhcp-vendorclass=set:nb,PXEClient
dhcp-vendorclass=set:nb,Linux ipconfig
dhcp-userclass=set:nb,iPXE
dhcp-ignore=tag:!nb
enable-tftp
tftp-root=/srv/netboot/tftp
log-dhcp
dhcp-match=set:efi-x86_64,option:client-arch,7
dhcp-match=set:efi-x86_64,option:client-arch,9
dhcp-match=set:efi-x86,option:client-arch,6
dhcp-userclass=set:ipxe,iPXE
dhcp-boot=tag:!ipxe,tag:!efi-x86_64,pxelinux.0
dhcp-boot=tag:!ipxe,tag:efi-x86_64,ipxe.efi
dhcp-boot=tag:ipxe,http://192.168.8.146/tftp/boot.ipxe
EOF

    cat > "$ROOTFS/etc/nginx/sites-available/netboot" << "EOF"
server {
    listen 80 default_server;
    server_name _;
    root /srv/netboot;
    autoindex on;
    location / {
        try_files $uri $uri/ =404;
    }
}
EOF
    rm -f "$ROOTFS/etc/nginx/sites-enabled/default"
    ln -sf /etc/nginx/sites-available/netboot "$ROOTFS/etc/nginx/sites-enabled/netboot"

    sed -i "s|^#*anonymous_enable=.*|anonymous_enable=YES|" "$ROOTFS/etc/vsftpd.conf"
    grep -q "^no_anon_password=" "$ROOTFS/etc/vsftpd.conf" || cat >> "$ROOTFS/etc/vsftpd.conf" << "EOF"
no_anon_password=YES
anon_root=/srv/netboot
pasv_min_port=40000
pasv_max_port=40100
EOF
    sed -i "s|^#*write_enable=.*|write_enable=YES|" "$ROOTFS/etc/vsftpd.conf"

    cat > "$ROOTFS/usr/local/sbin/netboot-rebuild-menu" << "EOF"
#!/bin/sh
set -eu
TFTP_DIR="/srv/netboot/tftp"
IMG_DIR="/srv/netboot/images"
SERVER_IP=$(ip -4 -o addr show eth0 2>/dev/null | awk '{print $4}' | cut -d/ -f1 | head -n1)
[ -z "$SERVER_IP" ] && SERVER_IP="192.168.8.146"

mkdir -p "$TFTP_DIR/pxelinux.cfg"

cat > "$TFTP_DIR/pxelinux.cfg/default" << EOM
DEFAULT vesamenu.c32
PROMPT 0
TIMEOUT 100
MENU TITLE ODROID-X2 Network Boot Menu

LABEL local
  MENU LABEL ^0. Boot from Local Disk
  LOCALBOOT 0
EOM

cat > "$TFTP_DIR/boot.ipxe" << EOM
#!ipxe
:start
menu ODROID-X2 Network Boot Menu (UEFI/iPXE)
item --gap -- Available Images:
item local 0. Boot from Local Disk
EOM

i=1
for meta in "$IMG_DIR"/*/meta.env; do
  [ -f "$meta" ] || continue
  . "$meta"
  cat >> "$TFTP_DIR/pxelinux.cfg/default" << EOM

LABEL $SLUG
  MENU LABEL ^${i}. $TITLE
  KERNEL images/${SLUG}/${KERNEL}
  INITRD images/${SLUG}/${INITRD}
  APPEND ${APPEND_ARGS}
EOM
  cat >> "$TFTP_DIR/boot.ipxe" << EOM
item ${SLUG} ${i}. ${TITLE}
EOM
  i=$((i + 1))
done

cat >> "$TFTP_DIR/boot.ipxe" << EOM
item --gap --
item shell iPXE Shell
item reboot Reboot
choose --timeout 10000 --default local target && goto \${target} || goto local

:local
exit

:shell
shell

:reboot
reboot
EOM

for meta in "$IMG_DIR"/*/meta.env; do
  [ -f "$meta" ] || continue
  . "$meta"
  cat >> "$TFTP_DIR/boot.ipxe" << EOM

:${SLUG}
kernel http://${SERVER_IP}/tftp/images/${SLUG}/${KERNEL} ${APPEND_ARGS}
initrd http://${SERVER_IP}/tftp/images/${SLUG}/${INITRD}
boot || goto start
EOM
done
EOF
    chmod 755 "$ROOTFS/usr/local/sbin/netboot-rebuild-menu"

    cat > "$ROOTFS/usr/local/sbin/netboot-add-iso" << "EOF"
#!/bin/sh
set -eu
if [ "$#" -lt 3 ]; then
  echo "Usage: $0 <slug> <title> <iso-path>"
  exit 1
fi
SLUG="$1"
TITLE="$2"
ISO="$3"
SERVER_IP=$(ip -4 -o addr show eth0 2>/dev/null | awk '{print $4}' | cut -d/ -f1 | head -n1)
[ -z "$SERVER_IP" ] && SERVER_IP="192.168.8.146"

OUT_TFTP="/srv/netboot/tftp/images/$SLUG"
OUT_IMG="/srv/netboot/images/$SLUG"
mkdir -p "$OUT_TFTP" "$OUT_IMG" /srv/netboot/isos

ISO_NAME=$(basename "$ISO")
if [ "$(realpath "$ISO")" != "$(realpath "/srv/netboot/isos/$ISO_NAME" 2>/dev/null || echo "")" ]; then
  ln -sf "$ISO" "/srv/netboot/isos/$ISO_NAME"
fi

LIST=$(7z l -slt "$ISO" 2>/dev/null || true)
if echo "$LIST" | grep -q "Path = casper/vmlinuz"; then
  7z x -y -o"$OUT_IMG" "$ISO" "casper" ".disk" > /dev/null
  cp -f "$OUT_IMG/casper/vmlinuz" "$OUT_TFTP/vmlinuz"
  INITRD_FILE=$(ls "$OUT_IMG/casper"/initrd* | head -n1)
  cp -f "$INITRD_FILE" "$OUT_TFTP/$(basename "$INITRD_FILE")"
  cat > "$OUT_IMG/meta.env" << EOM
SLUG="$SLUG"
TITLE="$TITLE"
KERNEL="vmlinuz"
INITRD="$(basename "$INITRD_FILE")"
APPEND_ARGS="boot=casper netboot=nfs nfsroot=${SERVER_IP}:/srv/netboot/images/${SLUG} ip=dhcp edd=off ---"
EOM
elif echo "$LIST" | grep -q "Path = live/vmlinuz"; then
  7z x -y -o"$OUT_IMG" "$ISO" "live/vmlinuz*" "live/initrd*" "live/filesystem.squashfs" > /dev/null
  VMLINUZ_FILE=$(ls "$OUT_IMG/live"/vmlinuz* | head -n1)
  INITRD_FILE=$(ls "$OUT_IMG/live"/initrd* | head -n1)
  cp -f "$VMLINUZ_FILE" "$OUT_TFTP/$(basename "$VMLINUZ_FILE")"
  cp -f "$INITRD_FILE" "$OUT_TFTP/$(basename "$INITRD_FILE")"
  cp -f "$OUT_IMG/live/filesystem.squashfs" "$OUT_IMG/filesystem.squashfs"
  cat > "$OUT_IMG/meta.env" << EOM
SLUG="$SLUG"
TITLE="$TITLE"
KERNEL="$(basename "$VMLINUZ_FILE")"
INITRD="$(basename "$INITRD_FILE")"
APPEND_ARGS="boot=live components fetch=http://${SERVER_IP}/images/${SLUG}/filesystem.squashfs ip=dhcp edd=off"
EOM
else
  echo "Unsupported ISO layout (no casper/vmlinuz or live/vmlinuz)"
  exit 1
fi

grep -q "^/srv/netboot/images/${SLUG} " /etc/exports 2>/dev/null || echo "/srv/netboot/images/${SLUG} 192.168.8.0/24(ro,no_root_squash)" >> /etc/exports
systemctl reload-or-restart unfs3 2>/dev/null || true
/usr/local/sbin/netboot-rebuild-menu
echo "Added $SLUG ($TITLE) to netboot menu."
EOF
    chmod 755 "$ROOTFS/usr/local/sbin/netboot-add-iso"

    mkdir -p "$ROOTFS/srv/netboot/tftp/pxelinux.cfg" "$ROOTFS/srv/netboot/tftp/images" "$ROOTFS/srv/netboot/images" "$ROOTFS/srv/netboot/isos"
    chroot "$ROOTFS" bash -c "
      cp -L /usr/lib/PXELINUX/pxelinux.0 /usr/lib/PXELINUX/lpxelinux.0 \
        /usr/lib/syslinux/modules/bios/ldlinux.c32 /usr/lib/syslinux/modules/bios/libcom32.c32 \
        /usr/lib/syslinux/modules/bios/libutil.c32 /usr/lib/syslinux/modules/bios/menu.c32 \
        /usr/lib/syslinux/modules/bios/vesamenu.c32 \
        /usr/lib/ipxe/ipxe.pxe /usr/lib/ipxe/undionly.kpxe /usr/lib/ipxe/ipxe.efi /usr/lib/ipxe/snponly.efi \
        /srv/netboot/tftp/
      /usr/local/sbin/netboot-rebuild-menu
      systemctl enable ssh.service NetworkManager.service NetworkManager-wait-online.service \
        seatd.service avahi-daemon.service rpcbind.service unfs3.service dnsmasq.service \
        nginx.service vsftpd.service || true
    "

    cat > "$ROOTFS/usr/local/sbin/install-to-emmc" << "EOF"
#!/bin/bash
# Copy running ODROID-X2 SD system to eMMC (armbian-install equivalent)
set -euo pipefail
if [ "$(id -u)" -ne 0 ]; then
  echo "Run as root: sudo install-to-emmc" >&2
  exit 1
fi

ROOT_DEV=$(findmnt -n -o SOURCE /)
ROOT_DISK=$(lsblk -no pkname "$ROOT_DEV" | head -n1)
TARGET=""
for d in /dev/mmcblk0 /dev/mmcblk1; do
  [ -b "$d" ] || continue
  [ "$(basename "$d")" = "$ROOT_DISK" ] && continue
  TARGET="$d"
  break
done

if [ -z "$TARGET" ]; then
  echo "ERROR: No target eMMC device found (running from $ROOT_DEV)." >&2
  exit 1
fi

echo "Target eMMC: $TARGET (running from $ROOT_DEV)"
read -p "ALL DATA ON $TARGET WILL BE ERASED! Continue? [y/N] " ans
[ "$ans" = "y" ] || [ "$ans" = "Y" ] || exit 1

sfdisk "$TARGET" << SFD
label: dos
4MiB,128MiB,c,*
132MiB,,L
SFD
partprobe "$TARGET" 2>/dev/null || blockdev --rereadpt "$TARGET" || true
sleep 2

mkfs.vfat -F 32 -n BOOT_EMMC "${TARGET}p1"
mkfs.ext4 -F -L rootfs_emmc "${TARGET}p2"

UBOOT_DIR="/usr/lib/linux-u-boot-odroidx2"
if [ -f "$UBOOT_DIR/platform_install.sh" ]; then
  bash -c "source $UBOOT_DIR/platform_install.sh; DIR=$UBOOT_DIR; write_uboot_platform $UBOOT_DIR $TARGET"
fi

MNT="/mnt/emmc_install"
mkdir -p "$MNT"
mount "${TARGET}p2" "$MNT"
mkdir -p "$MNT/boot"
mount "${TARGET}p1" "$MNT/boot"

echo "Copying rootfs to eMMC (this may take a few minutes)..."
rsync -aAXH --exclude='/dev/*' --exclude='/proc/*' --exclude='/sys/*' --exclude='/tmp/*' --exclude='/run/*' --exclude='/mnt/*' --exclude='/media/*' --exclude='/srv/netboot/*' / "$MNT/"
cp -a /boot/* "$MNT/boot/"
sed -i "s|/dev/mmcblk2p2|/dev/mmcblk0p2|g; s|/dev/mmcblk2p1|/dev/mmcblk0p1|g; s|LABEL=rootfs|/dev/mmcblk0p2|g; s|LABEL=BOOT|/dev/mmcblk0p1|g" "$MNT/etc/fstab"
sed -i "s|/dev/mmcblk2p2|/dev/mmcblk0p2|g; s|LABEL=rootfs|/dev/mmcblk0p2|g" "$MNT/boot/extlinux/extlinux.conf"
cat > "$MNT/boot/boot.cmd" << BCMD
setenv bootargs "console=ttySAC1,115200n8 console=tty1 root=/dev/mmcblk0p2 rootwait rw"
load mmc 0:1 \${kernel_addr_r} /zImage
load mmc 0:1 \${fdt_addr_r} /exynos4412-odroidx2.dtb
bootz \${kernel_addr_r} - \${fdt_addr_r}
BCMD
mkimage -A arm -O linux -T script -C none -n "odroidx2 emmc" -d "$MNT/boot/boot.cmd" "$MNT/boot/boot.scr" 2>/dev/null || true
sync
umount "$MNT/boot" "$MNT"
echo "Done! Power off, remove SD card, and boot from eMMC."
EOF
    chmod 755 "$ROOTFS/usr/local/sbin/install-to-emmc"
    ln -sf /usr/local/sbin/install-to-emmc "$ROOTFS/usr/local/sbin/armbian-install"

    cat > "$ROOTFS/usr/local/bin/sway-status" << "EOF"
#!/usr/bin/env python3
"""Interactive i3bar-protocol status command for Sway on ODROID-X2."""
import json
import os
import re
import signal
import subprocess
import sys
import threading
import time

os.environ.setdefault("XDG_RUNTIME_DIR", f"/run/user/{os.getuid()}")
wake = threading.Event()
signal.signal(signal.SIGUSR1, lambda *_: wake.set())


def run_out(cmd):
    try:
        return subprocess.check_output(cmd, stderr=subprocess.DEVNULL, text=True, timeout=2).strip()
    except Exception:
        return ""


def get_vol():
    out = run_out(["wpctl", "get-volume", "@DEFAULT_AUDIO_SINK@"])
    m = re.search(r"Volume:\s*([0-9.]+)", out)
    if not m:
        return "VOL: --", "#a6adc8"
    pct = round(float(m.group(1)) * 100)
    if "[MUTED]" in out:
        return f"VOL: MUTE ({pct}%)", "#f38ba8"
    return f"VOL: {pct}%", "#89b4fa"


def click_reader():
    for raw in sys.stdin:
        line = raw.strip().lstrip(",")
        if not line or line in ("[", "]"):
            continue
        try:
            ev = json.loads(line)
        except Exception:
            continue
        if ev.get("name") == "vol":
            btn = ev.get("button")
            if btn == 1:
                subprocess.run(["wpctl", "set-mute", "@DEFAULT_AUDIO_SINK@", "toggle"], check=False)
            elif btn == 3:
                subprocess.Popen(["pavucontrol"], start_new_session=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            elif btn == 4:
                subprocess.run(["wpctl", "set-volume", "-l", "1.5", "@DEFAULT_AUDIO_SINK@", "5%+"], check=False)
            elif btn == 5:
                subprocess.run(["wpctl", "set-volume", "@DEFAULT_AUDIO_SINK@", "5%-"], check=False)
            wake.set()


sys.stdout.write(json.dumps({"version": 1, "click_events": True}) + "\n[\n")
sys.stdout.flush()
threading.Thread(target=click_reader, daemon=True).start()

while True:
    ip = (run_out(["hostname", "-I"]).split() or ["offline"])[0]
    mem_raw = run_out(["free", "-m"])
    mem = "--"
    for ln in mem_raw.splitlines():
        if ln.startswith("Mem:"):
            parts = ln.split()
            mem = f"{parts[2]}/{parts[1]}M"
            break
    temp = ""
    try:
        with open("/sys/class/thermal/thermal_zone0/temp") as f:
            temp = f" | {int(f.read().strip()) // 1000}C"
    except Exception:
        pass
    date = time.strftime("%Y-%m-%d %H:%M")
    vol_txt, vol_col = get_vol()
    blocks = [
        {"name": "sys", "full_text": f"ODROID-X2 | IP: {ip} | RAM: {mem}{temp} | {date}", "color": "#cdd6f4"},
        {"name": "vol", "full_text": f" {vol_txt} ", "color": vol_col, "background": "#1e1e2e"},
    ]
    sys.stdout.write(json.dumps(blocks) + ",\n")
    sys.stdout.flush()
    wake.clear()
    wake.wait(3.0)
EOF
    chmod 755 "$ROOTFS/usr/local/bin/sway-status"

    mkdir -p "$ROOTFS/home/odroid/.config/sway"
    cat > "$ROOTFS/home/odroid/.config/sway/config" << "EOF"
set $mod Mod4
set $term foot
set $menu bemenu-run -i --fn "JetBrains Mono 11" --tb "#181825" --tf "#89b4fa" --fb "#181825" --ff "#cdd6f4" --nb "#181825" --nf "#a6adc8" --hb "#1e1e2e" --hf "#89b4fa"

client.focused          #89b4fa #1e1e2e #cdd6f4 #89b4fa #89b4fa
client.focused_inactive #45475a #181825 #a6adc8 #45475a #45475a
client.unfocused        #313244 #181825 #6c7086 #313244 #313244
client.urgent           #f38ba8 #1e1e2e #f38ba8 #f38ba8 #f38ba8

default_border pixel 2
default_floating_border pixel 2
gaps inner 6
gaps outer 2
font pango:JetBrains Mono, DejaVu Sans Mono 11

output * bg #11111b solid_color
output * resolution 1920x1080@60Hz

exec sh -c "sleep 3; exec wayvnc 0.0.0.0 5900"

bindsym $mod+Return exec $term
bindsym $mod+d exec $menu
bindsym $mod+q kill
bindsym $mod+Shift+q kill
bindsym $mod+Shift+c reload
bindsym $mod+Shift+e exit

# Volume controls (multimedia keys + Win+=/Win+-/Win+m + Win+Shift+v mixer)
bindsym XF86AudioRaiseVolume exec wpctl set-volume -l 1.5 @DEFAULT_AUDIO_SINK@ 5%+ && pkill -USR1 -f sway-status
bindsym XF86AudioLowerVolume exec wpctl set-volume @DEFAULT_AUDIO_SINK@ 5%- && pkill -USR1 -f sway-status
bindsym XF86AudioMute exec wpctl set-mute @DEFAULT_AUDIO_SINK@ toggle && pkill -USR1 -f sway-status
bindsym $mod+equal exec wpctl set-volume -l 1.5 @DEFAULT_AUDIO_SINK@ 5%+ && pkill -USR1 -f sway-status
bindsym $mod+minus exec wpctl set-volume @DEFAULT_AUDIO_SINK@ 5%- && pkill -USR1 -f sway-status
bindsym $mod+m exec wpctl set-mute @DEFAULT_AUDIO_SINK@ toggle && pkill -USR1 -f sway-status
bindsym $mod+Shift+v exec pavucontrol

bindsym $mod+h focus left
bindsym $mod+j focus down
bindsym $mod+k focus up
bindsym $mod+l focus right
bindsym $mod+Left focus left
bindsym $mod+Down focus down
bindsym $mod+Up focus up
bindsym $mod+Right focus right

bindsym $mod+Shift+h move left
bindsym $mod+Shift+j move down
bindsym $mod+Shift+k move up
bindsym $mod+Shift+l move right
bindsym $mod+Shift+Left move left
bindsym $mod+Shift+Down move down
bindsym $mod+Shift+Up move up
bindsym $mod+Shift+Right move right

bindsym $mod+1 workspace number 1
bindsym $mod+2 workspace number 2
bindsym $mod+3 workspace number 3
bindsym $mod+4 workspace number 4
bindsym $mod+5 workspace number 5
bindsym $mod+Shift+1 move container to workspace number 1
bindsym $mod+Shift+2 move container to workspace number 2
bindsym $mod+Shift+3 move container to workspace number 3
bindsym $mod+Shift+4 move container to workspace number 4
bindsym $mod+Shift+5 move container to workspace number 5

bindsym $mod+b splith
bindsym $mod+v splitv
bindsym $mod+f fullscreen
bindsym $mod+s layout stacking
bindsym $mod+w layout tabbed
bindsym $mod+e layout toggle split
bindsym $mod+Shift+space floating toggle
floating_modifier $mod normal

bar {
    position top
    status_command /usr/local/bin/sway-status
    font pango:JetBrains Mono, DejaVu Sans Mono 11
    colors {
        statusline #cdd6f4
        background #181825
        focused_workspace  #89b4fa #1e1e2e #cdd6f4
        inactive_workspace #313244 #181825 #6c7086
        urgent_workspace   #f38ba8 #1e1e2e #f38ba8
    }
}
EOF
    cat > "$ROOTFS/usr/local/bin/start-sway" << "EOF"
#!/bin/sh
export WLR_NO_HARDWARE_CURSORS=1
export WLR_DRM_NO_MODIFIERS=1
export WLR_DRM_DEVICES=/dev/dri/card1
export WLR_RENDERER=${WLR_RENDERER:-pixman}
export WLR_RENDERER_ALLOW_SOFTWARE=1
export LIBGL_ALWAYS_SOFTWARE=1
export XDG_SESSION_TYPE=wayland
export XDG_CURRENT_DESKTOP=sway
export GDK_BACKEND=wayland,x11
export _JAVA_AWT_WM_NONREPARENTING=1
exec sway 2>&1 | tee /tmp/sway.log
EOF
    chmod 755 "$ROOTFS/usr/local/bin/start-sway"
    cat >> "$ROOTFS/home/odroid/.profile" << "EOF"
if [ -z "${WAYLAND_DISPLAY:-}" ] && [ "$(tty)" = "/dev/tty1" ]; then
  exec /usr/local/bin/start-sway
fi
EOF
    mkdir -p "$ROOTFS/etc/systemd/system/getty@tty1.service.d"
    cat > "$ROOTFS/etc/systemd/system/getty@tty1.service.d/autologin.conf" << "EOF"
[Service]
ExecStart=
ExecStart=-/sbin/agetty --autologin odroid --noclear %I $TERM
EOF
    mkdir -p "$ROOTFS/etc/wireplumber/main.lua.d"
    cat > "$ROOTFS/etc/wireplumber/main.lua.d/51-odroid-alsa.lua" << "EOF"
table.insert(alsa_monitor.rules, {
  matches = {
    {
      { "node.name", "matches", "alsa_output.*" },
    },
  },
  apply_properties = {
    ["audio.format"] = "S16LE",
    ["audio.rate"] = 48000,
    ["audio.channels"] = 2,
  },
})
EOF

    if [ -f /embeetle-assets/embeetle-py312-armhf.tar.gz ]; then
      mkdir -p "$ROOTFS/opt"
      tar -xzf /embeetle-assets/embeetle-py312-armhf.tar.gz -C "$ROOTFS/opt/"
      chroot "$ROOTFS" /opt/python3.12/bin/python3.12 -m pip install --no-cache-dir -q pieces_os_client
    fi
    git clone --depth 1 -b udooneo https://github.com/roboter/embeetle.git "$ROOTFS/home/odroid/embeetle"
    mkdir -p "$ROOTFS/home/odroid/embeetle/sys/bin"
    if [ -f /embeetle-assets/embeetle-sa-linux-armv7l.tar.gz ]; then
      tar -xzf /embeetle-assets/embeetle-sa-linux-armv7l.tar.gz -C "$ROOTFS/home/odroid/embeetle/sys"
    fi
    ln -sf /usr/bin/7za "$ROOTFS/home/odroid/embeetle/sys/bin/7za"
    ln -sf /usr/bin/diff "$ROOTFS/home/odroid/embeetle/sys/bin/diff"
    ln -sf /usr/bin/diff3 "$ROOTFS/home/odroid/embeetle/sys/bin/diff3"
    ln -sf /usr/bin/ssh "$ROOTFS/home/odroid/embeetle/sys/bin/ssh"
    cat > "$ROOTFS/usr/local/bin/embeetle" << "EOF"
#!/bin/sh
export PYTHONUNBUFFERED=1
export QT_QPA_PLATFORM=${QT_QPA_PLATFORM:-xcb}
export QT_XCB_GL_INTEGRATION=none
export LD_LIBRARY_PATH=/opt/python3.12/lib:/home/odroid/embeetle/sys/lib:${LD_LIBRARY_PATH:-}
if [ -t 1 ]; then
  /opt/python3.12/bin/python3.12 -X faulthandler /home/odroid/embeetle/beetle_core/embeetle.py -d "$@" 2>&1 | tee /tmp/embeetle.log
else
  exec /opt/python3.12/bin/python3.12 -X faulthandler /home/odroid/embeetle/beetle_core/embeetle.py -d "$@" > /tmp/embeetle.log 2>&1
fi
EOF
    chmod 755 "$ROOTFS/usr/local/bin/embeetle"
    mkdir -p "$ROOTFS/usr/share/applications"
    cat > "$ROOTFS/usr/share/applications/embeetle.desktop" << "EOF"
[Desktop Entry]
Name=Embeetle IDE
Comment=Embeetle IDE
Exec=/usr/local/bin/embeetle %F
Icon=/home/odroid/embeetle/beetle_core/resources/icons/logo/beetle_face.png
Terminal=false
Type=Application
Categories=Development;IDE;Electronics;
EOF
    cat > "$ROOTFS/usr/share/applications/mc-foot.desktop" << "EOF"
[Desktop Entry]
Name=Midnight Commander
Comment=Dual-pane file manager
Exec=foot -e mc
Icon=system-file-manager
Terminal=false
Type=Application
Categories=System;FileManager;
EOF
    chroot "$ROOTFS" chown -R odroid:odroid /home/odroid
    rm -f "$ROOTFS/usr/bin/qemu-arm-static"
    chroot "$ROOTFS" apt-get clean

    # 5. Create bootable SD image (5.5 GiB)
    IMG="/work/odroidx2-bookworm-sway.img"
    rm -f "$IMG"
    truncate -s 5632M "$IMG"
    parted -s "$IMG" mklabel msdos
    parted -s "$IMG" mkpart primary fat32 4MiB 132MiB
    parted -s "$IMG" mkpart primary ext4 132MiB 100%

    # Flash Exynos4412 bootloaders using Armbian platform_install.sh
    LOOP_RAW=$(losetup -f --show "$IMG")
    bash -c "source /tmp/uboot-deb/usr/lib/u-boot/platform_install.sh; DIR=$UBOOT_DIR; write_uboot_platform $UBOOT_DIR $LOOP_RAW"
    losetup -d "$LOOP_RAW"

    LOOP_P1=$(losetup -f --show -o $((4*1024*1024)) --sizelimit $((128*1024*1024)) "$IMG")
    LOOP_P2=$(losetup -f --show -o $((132*1024*1024)) "$IMG")
    trap "umount /tmp/sd/boot /tmp/sd 2>/dev/null || true; losetup -d $LOOP_P1 $LOOP_P2 2>/dev/null || true" EXIT
    mkfs.vfat -F 32 -n BOOT "$LOOP_P1"
    mkfs.ext4 -F -L rootfs "$LOOP_P2"

    mkdir -p /tmp/sd
    mount "$LOOP_P2" /tmp/sd
    mkdir -p /tmp/sd/boot
    mount "$LOOP_P1" /tmp/sd/boot
    rsync -aH "$ROOTFS/" /tmp/sd/
    cp /tmp/kout/zImage /tmp/sd/boot/
    cp /tmp/kout/exynos4412-odroidx2.dtb /tmp/sd/boot/
    mkdir -p /tmp/sd/boot/extlinux
    cat > /tmp/sd/boot/extlinux/extlinux.conf << "EOF"
DEFAULT odroidx2
LABEL odroidx2
  KERNEL /zImage
  FDT /exynos4412-odroidx2.dtb
  APPEND console=ttySAC1,115200n8 console=tty1 root=/dev/mmcblk2p2 rootwait rw
EOF
    cat > /tmp/sd/boot/boot.cmd << "EOF"
setenv bootargs "console=ttySAC1,115200n8 console=tty1 root=/dev/mmcblk2p2 rootwait rw"
if load mmc 2:1 ${kernel_addr_r} /zImage; then
  load mmc 2:1 ${fdt_addr_r} /exynos4412-odroidx2.dtb
else
  setenv bootargs "console=ttySAC1,115200n8 console=tty1 root=/dev/mmcblk0p2 rootwait rw"
  load mmc 0:1 ${kernel_addr_r} /zImage
  load mmc 0:1 ${fdt_addr_r} /exynos4412-odroidx2.dtb
fi
bootz ${kernel_addr_r} - ${fdt_addr_r}
EOF
    mkimage -A arm -O linux -T script -C none -n "odroidx2 boot" -d /tmp/sd/boot/boot.cmd /tmp/sd/boot/boot.scr
    sync
    echo "SUCCESS: $IMG"
DOCKER_EOF
