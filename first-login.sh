#!/usr/bin/env bash
#
# Run once after the first real boot. Handles the manual steps that can't
# (or shouldn't) be done from chroot or via symlinked dotfiles:
#
#   1. Enable system services (kept out of chroot for safety)
#      + daily AUR auto-update timer (system/systemd/)
#      + ThinkPad lap-mode power override (system/systemd/)
#      + ufw firewall, user services (hyprmoncfgd, gnome-keyring, sunshine)
#      + tailscale up without an exit node
#   2. GNOME color-scheme = prefer-dark (XDG hint picked up by Firefox/Electron)
#   3. User .desktop entries:
#        a. VSCode native-Wayland override
#        b. Helium profile launchers (personal + work)
#        c. Claude Code claude-cli:// URL handler
#   4. Timeshift BTRFS-mode config (timeshift-autosnap is a no-op without it)
#   5. Baseline Timeshift snapshot
#   6. Print the remaining manual checklist
#
# Idempotent — safe to re-run.

set -euo pipefail

if [ "${EUID:-$(id -u)}" -eq 0 ]; then
  echo "Run as your normal user — the script invokes sudo where needed." >&2
  exit 1
fi

step() { printf '\n==> %s\n' "$*"; }
note() { printf '    %s\n' "$*"; }

# 1. System services ----------------------------------------------------------
# Done from a real session (not chroot) so `enable --now` is safe for the
# non-display services; sddm is `enable` only so it picks up on next boot
# without yanking the current tty session.
step "Enabling system services"
SYSTEM_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/system/systemd"
sudo install -Dm644 -t /etc/systemd/system/grub-btrfsd.service.d "$SYSTEM_DIR"/grub-btrfsd.service.d/timeshift.conf
sudo systemctl daemon-reload
boot_services=(NetworkManager bluetooth cups cronie docker grub-btrfsd tailscaled proton.VPN)
for svc in "${boot_services[@]}"; do
  if sudo systemctl is-enabled "$svc" >/dev/null 2>&1; then
    note "$svc already enabled"
  else
    sudo systemctl enable --now "$svc"
    note "$svc enabled + started"
  fi
done
if sudo systemctl is-enabled sddm >/dev/null 2>&1; then
  note "sddm already enabled"
else
  sudo systemctl enable sddm
  note "sddm enabled (will start on next boot)"
fi

# 1b. Daily AUR auto-update timer.
# Copied, not linked: root must not run a unit the user can edit.
step "AUR auto-update timer"
sudo install -m 644 -t /etc/systemd/system "$SYSTEM_DIR"/aur-autoupdate@.{service,timer}
sudo systemctl daemon-reload
if sudo systemctl is-enabled "aur-autoupdate@$USER.timer" >/dev/null 2>&1; then
  note "already enabled (units refreshed)"
else
  sudo systemctl enable --now "aur-autoupdate@$USER.timer"
  note "enabled + started"
fi

# 1b2. Undo the ThinkPad lap-mode power cap; a stand trips the lap sensor.
step "Lap mode power override"
sudo install -m 755 -t /usr/local/bin "$SYSTEM_DIR"/../bin/lapmode-power
sudo install -m 644 -t /etc/systemd/system "$SYSTEM_DIR"/lapmode-power.service
sudo systemctl daemon-reload
if sudo systemctl is-enabled lapmode-power.service >/dev/null 2>&1; then
  sudo systemctl try-restart lapmode-power.service
  note "already enabled (unit refreshed)"
else
  sudo systemctl enable --now lapmode-power.service
  note "enabled + started"
fi

# 1c. Firewall: drop inbound except MikroTik WinBox, its discovery and Sunshine.
step "Firewall (ufw)"
for rule in 8291/tcp 5678/udp 20561/udp; do
  sudo ufw allow "$rule" >/dev/null
done
# Sunshine, reachable only over the tailnet
sudo ufw allow in on tailscale0 proto tcp to any port 47984,47989,47990,48010 >/dev/null
sudo ufw allow in on tailscale0 proto udp to any port 47998:48000,48002,48010 >/dev/null
if sudo ufw status | grep -q '^Status: active'; then
  note "already active (rules refreshed)"
else
  sudo ufw --force enable >/dev/null
  note "enabled"
fi
# ufw enable only flips ENABLED=yes; the unit loads the rules at boot
sudo systemctl enable ufw >/dev/null 2>&1

# 1d. User services; they start with the next graphical session.
step "User services"
user_services=(deepfilter-mic hyprmoncfgd hypridle hyprpaper gnome-keyring-daemon.socket app-dev.lizardbyte.app.Sunshine)
for svc in "${user_services[@]}"; do
  if systemctl --user is-enabled "$svc" >/dev/null 2>&1; then
    note "$svc already enabled"
  else
    systemctl --user enable "$svc"
    note "$svc enabled"
  fi
done

# 1e. Tailscale: tailscaled reconnects on every boot once up.
step "Tailscale"
# --reset drops any exit node or flag set by hand
sudo tailscale up --reset --exit-node=
note "connected, no exit node"

# 2. Dark mode hint -----------------------------------------------------------
step "GNOME color-scheme = prefer-dark"
if command -v gsettings >/dev/null 2>&1; then
  current=$(gsettings get org.gnome.desktop.interface color-scheme 2>/dev/null || echo "")
  if [ "$current" = "'prefer-dark'" ]; then
    note "already set"
  else
    gsettings set org.gnome.desktop.interface color-scheme 'prefer-dark'
    note "ok"
  fi
else
  note "gsettings unavailable — skipping"
fi

# 3. User .desktop entries ---------------------------------------------------
APPS_DIR="$HOME/.local/share/applications"
mkdir -p "$APPS_DIR"
desktop_dirty=0

# 3a. VSCode native Wayland override.
# code-flags.conf is ignored by visual-studio-code-bin, so the wayland flags
# have to go straight on the Exec= line.
step "VSCode native Wayland .desktop override"
# newer visual-studio-code-bin ships it as com.microsoft.VSCode.desktop
SYS_DESKTOP=/usr/share/applications/com.microsoft.VSCode.desktop
[ -f "$SYS_DESKTOP" ] || SYS_DESKTOP=/usr/share/applications/code.desktop
USR_DESKTOP="$APPS_DIR/$(basename "$SYS_DESKTOP")"
WL_FLAGS="--ozone-platform-hint=wayland --enable-features=WaylandWindowDecorations"
if [ ! -f "$SYS_DESKTOP" ]; then
  note "$SYS_DESKTOP missing — install visual-studio-code-bin first; skipping"
elif [ -f "$USR_DESKTOP" ] && grep -q 'ozone-platform-hint=wayland' "$USR_DESKTOP"; then
  note "already overridden"
else
  sed -E "s|^(Exec=(/usr/bin/)?code)( .*)?( %[FU])$|\\1\\3 ${WL_FLAGS}\\4|" \
    "$SYS_DESKTOP" > "$USR_DESKTOP"
  desktop_dirty=1
  note "ok ($USR_DESKTOP)"
fi

# 3b. Helium browser profile launchers (personal + work).
# Separate --user-data-dir + distinct StartupWMClass so Hyprland window rules
# can target them independently. Each is set as a candidate http(s) handler;
# the actual default is picked by config/mimeapps.list.
write_helium_profile() {
  local label="$1" slug="$2"
  local file="$APPS_DIR/helium-${slug}.desktop"
  local data_dir="$HOME/.config/net.imput.helium-${slug}"
  if [ -f "$file" ]; then
    note "helium-${slug}: already exists — leaving alone"
    return
  fi
  cat > "$file" <<EOF
[Desktop Entry]
Version=1.0
Name=Helium (${label})
GenericName=Web Browser
Comment=Helium browser using the ${label} profile
Exec=helium-browser --class=helium-${slug} --user-data-dir=${data_dir} %U
StartupNotify=true
StartupWMClass=helium-${slug}
Terminal=false
Icon=helium-browser
Type=Application
Categories=Network;WebBrowser;
MimeType=application/pdf;application/xhtml+xml;application/xml;image/gif;image/jpeg;image/png;image/webp;text/html;text/xml;x-scheme-handler/http;x-scheme-handler/https;
Actions=new-window;new-private-window;

[Desktop Action new-window]
Name=New Window
Exec=helium-browser --class=helium-${slug} --user-data-dir=${data_dir}

[Desktop Action new-private-window]
Name=New Incognito Window
Exec=helium-browser --class=helium-${slug} --user-data-dir=${data_dir} --incognito
EOF
  desktop_dirty=1
  note "helium-${slug}: written"
}
step "Helium browser profile launchers"
if ! command -v helium-browser >/dev/null 2>&1; then
  note "helium-browser not installed — skipping"
else
  write_helium_profile "Personal" personal
  write_helium_profile "Work"     work
fi

# 3c. Claude Code claude-cli:// URL handler.
# Browser deep-links into Claude Code (e.g. from the desktop OAuth flow).
# Must point at the real binary, not the bun-generated symlink wrapper, or
# argv parsing of --handle-uri breaks when invoked by xdg-open.
step "Claude Code URL handler (claude-cli://)"
CLAUDE_URL_DESKTOP="$APPS_DIR/claude-code-url-handler.desktop"
if [ -f "$CLAUDE_URL_DESKTOP" ]; then
  note "already exists — leaving alone"
elif ! command -v claude >/dev/null 2>&1; then
  note "claude not on PATH — run arch-setup.sh first; skipping"
else
  real_claude=$(readlink -f "$(command -v claude)")
  cat > "$CLAUDE_URL_DESKTOP" <<EOF
[Desktop Entry]
Name=Claude Code URL Handler
Comment=Handle claude-cli:// deep links for Claude Code
Exec="${real_claude}" --handle-uri %u
Type=Application
NoDisplay=true
MimeType=x-scheme-handler/claude-cli;
EOF
  desktop_dirty=1
  note "written ($CLAUDE_URL_DESKTOP)"
fi

if [ "$desktop_dirty" -eq 1 ]; then
  update-desktop-database "$APPS_DIR" >/dev/null 2>&1 || true
fi

# 4. Timeshift BTRFS mode -----------------------------------------------------
step "Timeshift BTRFS mode"
TS_CONF=/etc/timeshift/timeshift.json
if ! command -v timeshift >/dev/null 2>&1; then
  note "timeshift not installed — skipping"
else
  if [ ! -f "$TS_CONF" ]; then
    note "writing minimal BTRFS config"
    sudo mkdir -p "$(dirname "$TS_CONF")"
    sudo tee "$TS_CONF" >/dev/null <<'JSON'
{
  "btrfs_mode" : "true",
  "include_btrfs_home_for_backup" : "false",
  "include_btrfs_home_for_restore" : "false",
  "do_first_run" : "false",
  "stop_cron_emails" : "true",
  "schedule_monthly" : "false",
  "schedule_weekly" : "false",
  "schedule_daily" : "false",
  "schedule_hourly" : "false",
  "schedule_boot" : "true",
  "count_monthly" : "2",
  "count_weekly" : "3",
  "count_daily" : "5",
  "count_hourly" : "6",
  "count_boot" : "3",
  "exclude" : [],
  "exclude-apps" : []
}
JSON
  fi
  # without a device, --list shows no snapshots
  root_uuid=$(findmnt -no UUID /)
  if sudo jq -e --arg u "$root_uuid" '.btrfs_mode == "true" and .backup_device_uuid == $u' "$TS_CONF" >/dev/null; then
    note "already in BTRFS mode on $root_uuid"
  else
    sudo jq --arg u "$root_uuid" '.btrfs_mode = "true" | .backup_device_uuid = $u' "$TS_CONF" \
      | sudo tee "$TS_CONF.new" >/dev/null
    sudo mv "$TS_CONF.new" "$TS_CONF"
    note "BTRFS mode on $root_uuid"
  fi
fi

# 5. Baseline snapshot --------------------------------------------------------
step "Baseline Timeshift snapshot"
if ! command -v timeshift >/dev/null 2>&1; then
  note "timeshift not installed — skipping"
elif sudo timeshift --list 2>/dev/null | grep -q "post-install baseline"; then
  note "already exists"
else
  if sudo timeshift --create --comments "post-install baseline" >/dev/null 2>&1; then
    note "ok"
  else
    note "creation failed — open Timeshift GUI once to finalize device selection"
  fi
fi
# grub-btrfsd races an immediate reboot
if [ -x /etc/grub.d/41_snapshots-btrfs ]; then
  sudo /etc/grub.d/41_snapshots-btrfs >/dev/null 2>&1
  note "GRUB snapshot submenu regenerated"
fi

# 6. Remaining manual checklist ----------------------------------------------
step "Remaining manual steps"
note "- reboot       — picks up sddm, applies the docker group to your session"
note "- claude       — run from any project dir; first launch opens a browser for OAuth"
note "- proton vpn   — protonvpn signin <username>"
note "- blueman      — pair Bluetooth devices"
note "- printers     — http://localhost:631 (CUPS) if needed"

step "Done"
