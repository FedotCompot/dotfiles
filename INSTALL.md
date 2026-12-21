# Arch + Hyprland install playbook

End-to-end recipe for reinstalling (or cloning the setup to another box).
Designed to be run **from the Arch ISO**, chrooted into the new system —
clone this repo, run the two scripts, reboot, done.

Everything that *can* live in a config file already lives in this repo's
symlinked configs (`config/hypr/`, `config/waybar/`, `home/.inputrc`, …),
so this guide only covers what has to happen *before* those configs apply:
partitioning choices, the chroot dance, and a handful of post-boot manual
steps (Timeshift first run, Claude Code login).

## Contents

1. [Base install (archinstall)](#1-base-install-archinstall)
2. [Apply the dotfiles from chroot](#2-apply-the-dotfiles-from-chroot)
3. [First boot — manual one-time steps](#3-first-boot--manual-one-time-steps)
4. [Notes & gotchas (the "why")](#4-notes--gotchas-the-why)

---

## 1. Base install (archinstall)

Boot the latest Arch ISO. Connect (`iwctl` for Wi-Fi, ethernet is automatic),
then run:

```bash
archinstall
```

Walk through the menu. Non-obvious choices:

- **Disk configuration** — wipe the disk, pick **BTRFS** as the filesystem.
  Enable **zstd compression** and accept **default subvolumes** (so a
  snapshot rollback doesn't nuke `/home`).
- **Disk encryption: LUKS** on the root (btrfs) partition, not the ESP.
  The ESP stays plain FAT so GRUB can read the kernels without its own
  LUKS support; the initramfs `encrypt` hook asks for the passphrase
  once. archinstall writes the `cryptdevice=` parameter into
  `GRUB_CMDLINE_LINUX`.
- **Bootloader: GRUB** — picked even over systemd-boot, because
  `grub-btrfs` integration is the path of least resistance for bootable
  snapshots. Snapshot entries boot the *current* kernel from the FAT
  `/boot`; if that kernel is newer than the snapshot its modules are
  missing, so boot in only to run a Timeshift restore.
- **Kernels** — tick `linux` **and** `linux-lts` (LTS is the fallback when
  a mainline update breaks graphics or Docker).
- **Profile** — minimal. We bring our own desktop.
- **Keyboard layout** — US is fine for the installer; Hyprland config
  overrides it later.

Set root password, create the user, finish. **Don't reboot yet** — stay in
the live ISO so we can run the dotfiles scripts from the chroot.

## 2. Apply the dotfiles from chroot

Still in the Arch ISO, with the new system mounted at `/mnt`:

```bash
# A minimal profile ships without git
arch-chroot /mnt pacman -S --needed git

# Drop into the new system as your user (a login shell, so HOME/USER are yours)
arch-chroot /mnt su - <username>

git clone https://github.com/FedotCompot/dotfiles ~/personal/code/dotfiles
cd ~/personal/code/dotfiles

./install.sh             # symlink configs into $HOME and $HOME/.config
./arch-setup.sh          # multilib + pikaur + every pacman/aur package + groups
```

`arch-setup.sh` is idempotent (`--needed` everywhere, group-membership
checks). What it does:

1. Enables `[multilib]` in `/etc/pacman.conf`.
2. Bootstraps `pikaur` from AUR (only if missing).
3. Installs everything in `pacman.txt` (official repos) and `aur.txt` (AUR),
   importing the PGP keys AUR packages declare in `validpgpkeys` first
   (makepkg only verifies them, and pikaur aborts on an unknown key).
   Packages in `aur-manual.txt` are skipped: their sources need a manual
   download. Any other AUR package that fails to build (broken upstream)
   is skipped with `--skip-failed-build` and listed at the end.
4. Adds the user to every group listed in `usergroups.txt` (skips groups
   whose owning package isn't installed yet).
5. Sets `GRUB_TOP_LEVEL` to mainline (`grub-mkconfig` version-sorts
   `linux-lts` first) and regenerates `grub.cfg`, which also picks up
   `grub-btrfs`'s snapshot submenu.
6. Builds satty from the `FedotCompot/Satty` fork (`~/code/Satty`,
   `make install PREFIX=~/.local`, toolchain via `rustup`).
7. Installs `@anthropic-ai/claude-code` globally via bun.

System services are deliberately **not** enabled here — they're enabled
from `first-login.sh` after the first real boot, where `enable --now` is
safe and there's no risk of yanking an active session with sddm.

`install.sh` runs first so `pikaur.conf.template` is seeded before pikaur
writes its own default. It walks `home/` and `config/` and symlinks every
tracked file into `$HOME` / `$HOME/.config`, moving any pre-existing files
into `~/.dotfiles-backup/<timestamp>/` so nothing is lost. `--dry-run`
previews without touching anything.

Exit the chroot and reboot:

```bash
exit
reboot
```

The reboot drops you at a TTY login (sddm isn't enabled yet). Log in as
your user — `first-login.sh` flips on the display manager next.

## 3. First boot — run `first-login.sh`

From the TTY login on the first boot:

```bash
~/personal/code/dotfiles/first-login.sh
sudo reboot   # so sddm starts and group changes apply
```

It's idempotent. What it does:

1. Enables system services: `NetworkManager`, `bluetooth`, `cups`,
   `cronie` (runs Timeshift's boot schedule),
   `grub-btrfsd`, `tailscaled`, `proton.VPN` (with
   `enable --now`), and `sddm`
   (`enable` only — `--now` would yank the TTY session). `grub-btrfsd`
   gets a drop-in switching it to `--timeshift-auto`; the stock unit
   watches `/.snapshots`, which doesn't exist without snapper.
   Copies a logind drop-in so closing the lid locks the screen instead
   of suspending.
   Also turns on `ufw` (inbound dropped except WinBox `8291/tcp`,
   MikroTik discovery `5678/udp`, `20561/udp`, and Sunshine's ports on
   `tailscale0` only) and enables the user units `docker` (rootless
   daemon, made the default `docker context`), `hyprmoncfgd` (applies
   `config/hyprmoncfg/` profiles), `hypridle` (locks with hyprlock after
   15 idle minutes and before sleep), `hyprpaper` (wallpaper),
   `gnome-keyring-daemon.socket` (Secret
   Service; sddm's PAM stack unlocks it with the login password) and
   Sunshine (Moonlight host, started with the graphical session).
   Finally brings Tailscale up with no exit node (`--reset` clears any
   set by hand); a fresh box prints a login URL here. `tailscaled` keeps
   it connected on later boots.
2. Sets `org.gnome.desktop.interface color-scheme` to `prefer-dark` so
   Firefox/Electron pick up the XDG dark hint.
3. Writes a few user `.desktop` entries into
   `~/.local/share/applications/` (can't be tracked dotfiles — they have
   to be generated against system files or runtime-resolved paths):
   - `com.microsoft.VSCode.desktop` with Wayland flags appended to `Exec=`
     (see [§4](#4-notes--gotchas-the-why)).
   - `helium-personal.desktop` + `helium-work.desktop` — separate
     `--user-data-dir` profiles with distinct `StartupWMClass` so Hyprland
     window rules can target them independently.
   - `claude-code-url-handler.desktop` — registers `claude-cli://` so the
     browser can deep-link into Claude Code (`Exec=` points at the real
     binary `readlink -f`'d from `command -v claude`, not the bun wrapper).
4. Writes a minimal `/etc/timeshift/timeshift.json` in BTRFS mode if one
   doesn't exist yet, then makes sure `btrfs_mode` is `true` and
   `backup_device_uuid` is the root filesystem's (without it
   `timeshift --list` shows no snapshots).
   `timeshift-autosnap` is a no-op without this — its pacman hook would
   silently fail to take pre-update snapshots.
5. Takes a baseline Timeshift snapshot tagged `post-install baseline`.
6. Prints the things still requiring manual action:
   - `claude` — first run opens a browser for OAuth.
   - `protonvpn signin <username>`.
   - Bluetooth pairing via `blueman`.
   - Printers via the CUPS web UI (`http://localhost:631`).

If you want a richer snapshot schedule than the boot-only default
(e.g. 1 daily, 2 boot), open the Timeshift GUI once and tweak — the
script only sets the minimum `timeshift-autosnap` needs.

## 4. Notes & gotchas (the "why")

Context for choices baked into the configs and package lists. Useful when
something looks weird and you need to know whether to touch it.

### Keyboard

`config/hypr/input.lua` includes `nodeadkeys:false` in `kb_options` to
keep `'`, `"`, and `` ` `` from behaving as dead keys under the `intl`
variant.

### Electron / Wayland blur

By default Electron apps launch under **XWayland** and render at 1× then
get stretched — everything looks fuzzy. Two layers of fix in
`config/hypr/hyprland.lua`:

- `ELECTRON_OZONE_PLATFORM_HINT=wayland` and `NIXOS_OZONE_WL=1` cover most
  apps globally.
- `visual-studio-code-bin` ignores `~/.config/code-flags.conf`, so its
  Wayland flags have to go on the `Exec=` line of a local override at
  `~/.local/share/applications/com.microsoft.VSCode.desktop` (copy from
  `/usr/share/applications/com.microsoft.VSCode.desktop`, append
  `--ozone-platform-hint=wayland --enable-features=WaylandWindowDecorations`,
  then `update-desktop-database ~/.local/share/applications/`).

Do **not** add `--enable-wayland-ime` to VSCode — the IME swallows special
keys like the backtick and breaks shortcuts.

Verify a running app's mode with:

```bash
hyprctl clients | grep -E "class|xwayland"
```

`xwayland: 0` = native Wayland. `xwayland: 1` = still on the compatibility
layer (something didn't take).

### Noise-suppressed mic (DeepFilterNet)

`config/pipewire/deepfilter-mic.conf` runs DeepFilterNet 3
(`deepfilternet-plugin-pipewire-bin`) as a virtual source, **DeepFilterNet
Mic**, which outranks hardware mics as the default source. It runs in its own
PipeWire process, `deepfilter-mic.service`: the plugin aborts when the CPU is
too busy to keep up, and inside the main daemon that took down all audio. Now
only the mic restarts. It doesn't use the stock `filter-chain.service`, because
that would also load the package's example source from
`/etc/pipewire/filter-chain.conf.d/`. Pick the real mic
that feeds it in **pavucontrol → Recording → DeepFilterNet Mic**; WirePlumber
remembers the choice. Until you pick one, WirePlumber chooses on its own and
may grab the `snd_aloop` loopback. If an older default source is remembered,
run `wpctl set-default` with the DeepFilterNet Mic id once. The filter costs
about a quarter of one core, and only while something records.

### VSCode: use the Microsoft binary

`visual-studio-code-bin` (AUR), not the open-source `code` package — only
the Microsoft binary has working **Remote - SSH** and **Dev Containers**
extensions (license-gated).

### Skip Flameshot

Flameshot doesn't work reliably on Hyprland (window tiles wrong,
multi-monitor breaks, clipboard fails silently). The screenshot binds in
`config/hypr/binds.lua` use `grim` + `slurp` + `grimblast` + `swappy`
instead. Modular, works.

### Skip Homebrew

On Arch, the AUR covers ~everything Homebrew provides, and `linuxbrew`
duplicates `glibc`/`gcc`/etc. under `/home/linuxbrew/`, which causes
occasional weirdness. Only install it if something at work has `brew`
hardcoded in a Makefile.

### Bracketed paste

`home/.inputrc` disables bracketed paste (`set enable-bracketed-paste
off`). Without this, pasting into bash shows
`^[[200~sudo pacman -S …~` instead of the actual command — the terminal
is wrapping pasted text in escape sequences that the shell isn't
unwrapping.

### Dark mode chain

Four layers, all already wired up by the symlinked configs:

- **XDG hint** for Wayland-aware apps (Firefox, Electron): set via
  `gsettings set org.gnome.desktop.interface color-scheme 'prefer-dark'`
  on first login if not already.
- **GTK** — `adw-gtk3-dark`, via `nwg-look` config.
- **Qt** — `qt5ct` + `qt6ct` → `kvantum` dark.
- **Env vars** in `config/hypr/hyprland.lua`: `GTK_THEME=adw-gtk3-dark`,
  `QT_QPA_PLATFORMTHEME=qt6ct`, `QT_STYLE_OVERRIDE=kvantum`.
