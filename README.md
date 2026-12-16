# ODROID-X2 Debian Bookworm + Sway + Embeetle IDE

Custom image builder and board configuration for the **Hardkernel ODROID-X2 (Exynos4412)**, forked from [`armbian/build`](https://github.com/armbian/build).

It builds a bootable `armhf` **Debian 12 (Bookworm)** SD/eMMC image (`odroidx2-bookworm-sway.img`) with **Linux 6.12 LTS**, **Sway (Wayland)** desktop, **Embeetle IDE**, **HDMI audio (PipeWire/WirePlumber)**, **USB-Serial drivers**, **VNC**, **mDNS**, and an **eMMC installer**.

![ODROID-X2 Sway + Embeetle IDE Live Desktop](odroidx2_screen.png)

---

## Requirements

### Build Host
- **Docker** with `--privileged` container support (required for `qemu-user-static` / `binfmt_misc`, `chroot`, and loop-device image assembly).
- **Internet access** during build to fetch:
  - Linux `6.12.y` from `git.kernel.org`
  - Debian `bookworm` packages from `deb.debian.org`
  - `pieces_os_client` via `pip`
  - [`roboter/embeetle`](https://github.com/roboter/embeetle) (`udooneo` branch)
- **Disk space:** ~15 GB free (Docker volume `odroidx2-linux612` for Linux kernel source/build + temporary rootfs + `5.5 GiB` output image).

### Required Prebuilt Assets
`./build-odroidx2-sway.sh` expects the following files to already exist on the host:

1. **Armbian ODROID-X2 U-Boot `.deb` package** in `output/debs/`:
   ```text
   output/debs/linux-u-boot-odroidx2-current_*.deb
   ```
   Generate it first with Armbian if not already present:
   ```bash
   ./compile.sh BOARD=odroidx2 RELEASE=trixie BUILD_DESKTOP=no BUILD_MINIMAL=yes KERNEL_CONFIGURE=no
   ```
2. **Embeetle `armhf` bundles** in `../mkudoobuntu/tools/out/` (mounted read-only into the build container as `/embeetle-assets`):
   - `embeetle-py312-armhf.tar.gz` (Python 3.12 runtime for `armhf`)
   - `embeetle-sa-linux-armv7l.tar.gz` (Embeetle Source Analyzer binaries/libs for `armv7l`)

### Target Hardware
- **ODROID-X2** (Samsung Exynos4412)
- **microSD card** (>= 8 GB) to boot the generated image
- Optional **eMMC module** (>= 8 GB) if installing internally via `install-to-emmc`
- Optional **UART serial console** on `ttySAC1` (`115200 8N1`) for early U-Boot/kernel logs

---

## Changes Over Upstream `armbian/build`

### Repository Files
- Added [`build-odroidx2-sway.sh`](build-odroidx2-sway.sh): self-contained Docker build script generating `odroidx2-bookworm-sway.img` (`5632M`).
- Updated [`config/kernel/linux-odroidu2-current.config`](config/kernel/linux-odroidu2-current.config): disabled `CONFIG_NETFILTER`, `CONFIG_NETFILTER_XT_TARGET_DSCP`, `CONFIG_NETFILTER_XT_TARGET_MARK`, `CONFIG_NETFILTER_XT_MATCH_DSCP`, and `CONFIG_NETFILTER_XT_MATCH_MARK` for Armbian's `compile.sh` run.

### Kernel & Device Tree (`Linux 6.12.y`, `exynos_defconfig`)
- **HDMI Audio Routing (`exynos4412-odroidx.dts`):** Patches `&sound` routes (`"Line", "HDMI"` and `"HDMI", "TX"`) so Exynos4412 HDMI audio outputs properly with `odroid.c` (`card->fully_routed = true`).
- **USB-to-Serial Drivers:** Enables modules needed for Arduino/microcontroller flashing (`CH340/CH341`, `FTDI`, `CP210x`, `PL2303`):
  - `CONFIG_USB_SERIAL=m`, `CONFIG_USB_SERIAL_GENERIC=y`
  - `CONFIG_USB_SERIAL_CH341=m`
  - `CONFIG_USB_SERIAL_FTDI_SIO=m`
  - `CONFIG_USB_SERIAL_CP210X=m`
  - `CONFIG_USB_SERIAL_PL2303=m`

### Rootfs, Desktop & Applications
- **Base OS & Bootloader:**
  - `debootstrap` Debian 12 Bookworm (`armhf`), hostname `odroidx2`, `avahi-daemon` (`odroidx2.local`), `NetworkManager`, `openssh-server`.
  - Exynos4412 U-Boot + bootloader blobs written via Armbian's `platform_install.sh`.
  - Dual-target `boot.cmd` -> `boot.scr` (tries SD `mmc 2:1` first, falls back to eMMC `mmc 0:1`) and `extlinux/extlinux.conf`.
  - **`/usr/local/sbin/install-to-emmc`** (symlinked as **`/usr/local/sbin/armbian-install`**): partitions and formats `/dev/mmcblk0`, writes Exynos4412 bootloaders, syncs `/` and `/boot`, and updates `/etc/fstab`, `extlinux.conf`, and `boot.scr` for eMMC boot.
- **Sway Wayland Desktop:**
  - Auto-login on `tty1` for user `odroid`, launching `/usr/local/bin/start-sway` (`WLR_DRM_DEVICES=/dev/dri/card1`, `WLR_RENDERER=pixman`, `LIBGL_ALWAYS_SOFTWARE=1`, `WLR_NO_HARDWARE_CURSORS=1`, `WLR_DRM_NO_MODIFIERS=1`, `_JAVA_AWT_WM_NONREPARENTING=1`).
  - Catppuccin-styled Sway config (`/home/odroid/.config/sway/config`), `1920x1080@60Hz`, `foot` terminal, `bemenu-run` launcher, `grim`, and `wayvnc` listening on port `5900`.
  - Custom interactive status bar (`/usr/local/bin/sway-status`) showing `ODROID-X2 | IP | RAM | CPU Temp | Time | VOL`:
    - Left-click `VOL:` to mute/unmute
    - Right-click `VOL:` to launch `pavucontrol`
    - Scroll up/down on `VOL:` to adjust volume +/-5%
- **Audio Stack:**
  - `alsa-utils`, `pipewire`, `pipewire-alsa`, `pipewire-pulse`, `wireplumber`, `pavucontrol`.
  - `/etc/wireplumber/main.lua.d/51-odroid-alsa.lua` forces `S16LE`, `48000 Hz`, 2 channels on `alsa_output.*` for reliable ODROID-X2 HDMI playback.
- **Embeetle IDE & Embedded Dev Tools:**
  - Python 3.12 runtime in `/opt/python3.12` (+ `pieces_os_client`).
  - Embeetle (`udooneo` branch) installed to `/home/odroid/embeetle` with Source Analyzer in `sys/` and symlinks for `7za`, `diff`, `diff3`, `ssh`.
  - Wrapper `/usr/local/bin/embeetle` (`QT_QPA_PLATFORM=xcb`, `QT_XCB_GL_INTEGRATION=none`) + desktop entries (`embeetle.desktop`, `mc-foot.desktop`).
  - Installed packages: `gcc-arm-none-eabi`, `libnewlib-arm-none-eabi`, `libstdc++-arm-none-eabi-newlib`, `arduino`, `qt6-wayland`, `qt6-qpa-plugins`, `libqt6widgets6`, `libqt6printsupport6`, `libqt6svg6`, `libqt6test6`, `codeblocks`, `geany`, `falkon`, `firefox-esr`, `thunar`, `mc`, `htop`, `neofetch`, `tcpdump`, `p7zip-full`.
- **Static Networking & PXE / iPXE / HTTP / FTP / NFS Netboot Server:**
  - NetworkManager profile (`/etc/NetworkManager/system-connections/Wired connection 1.nmconnection`) pins `eth0` MAC to `02:4F:44:52:4F:01` with static IP `192.168.8.146/24` (gateway `192.168.8.1`).
  - `/etc/fstab` mounts `LABEL=NETBOOT` at `/srv/netboot` (`nofail`, `x-systemd.device-timeout=5`).
  - `dnsmasq` (`/etc/dnsmasq.d/netboot.conf` + `wait-net.conf` systemd drop-in): proxy/PXE-filtered DHCP (`PXEClient`, `Linux ipconfig`, `iPXE`) and TFTP serving `pxelinux.0`, `ipxe.efi`, and `/srv/netboot/tftp/boot.ipxe`.
  - `nginx` (`/etc/nginx/sites-available/netboot`) and anonymous `vsftpd` (`/etc/vsftpd.conf`) serving `/srv/netboot` over HTTP (port `80`) and FTP (passive ports `40000-40100`).
  - User-space NFSv3 server `unfs3` `0.11.0` compiled to `/usr/local/sbin/unfsd` (`unfs3.service`, `/etc/exports`, `rpcbind`).
  - Helper scripts `/usr/local/sbin/netboot-add-iso` and `/usr/local/sbin/netboot-rebuild-menu` to register live ISOs (`casper` or `live`) and regenerate BIOS PXELINUX + UEFI iPXE boot menus.

---

## Building the Image

```bash
chmod +x build-odroidx2-sway.sh
./build-odroidx2-sway.sh
```

Output image: `odroidx2-bookworm-sway.img` (`5.5 GiB`, partition 1: `128 MiB` FAT32 `BOOT`, partition 2: `ext4` `rootfs`).

### Flash to microSD

```bash
# Replace /dev/diskX (macOS) or /dev/sdX (Linux) with your SD card device
sudo dd if=odroidx2-bookworm-sway.img of=/dev/rdiskX bs=4m status=progress
sync
```

### Install from SD Card to eMMC

Boot the ODROID-X2 from the SD card, then run:

```bash
sudo install-to-emmc
# or: sudo armbian-install
```

Power off, remove the SD card (and SD-boot jumper if fitted), and power back on to boot from eMMC.

---

## Default Credentials, Network & Controls

| Item | Value |
|:--|:--|
| Default User / Password | `odroid` / `odroid` |
| Root Password | `odroid` |
| Hostname / mDNS | `odroidx2` / `odroidx2.local` |
| Static LAN IP (`eth0`) | `192.168.8.146/24` (MAC `02:4F:44:52:4F:01`) |
| Netboot Storage / Services | `/srv/netboot` (TFTP, HTTP `:80`, FTP `:21`, NFSv3 `unfsd`) |
| VNC Server | `wayvnc` on `0.0.0.0:5900` |
| Serial Console | `ttySAC1`, `115200 8N1` |

### Sway Keybindings (`$mod = Super / Win`)

| Keybinding | Action |
|:--|:--|
| `$mod + Return` | Open `foot` terminal |
| `$mod + d` | Open `bemenu-run` launcher |
| `$mod + q` / `$mod + Shift + q` | Close focused window |
| `$mod + Shift + c` | Reload Sway config |
| `$mod + Shift + e` | Exit Sway |
| `$mod + =` / `XF86AudioRaiseVolume` | Volume +5% |
| `$mod + -` / `XF86AudioLowerVolume` | Volume -5% |
| `$mod + m` / `XF86AudioMute` | Toggle mute |
| `$mod + Shift + v` | Launch `pavucontrol` |
| `$mod + h/j/k/l` or Arrow keys | Focus window |
| `$mod + 1..5` | Switch workspace 1–5 |
| `$mod + f` / `$mod + Shift + Space` | Fullscreen / Toggle floating |
