#!/usr/bin/env bash
# Builds a Windows-style live/installable ISO with Wine.
# Run on Debian 13 (trixie), 64-bit:  sudo bash build-distro.sh
set -euo pipefail

[ "$(id -u)" -eq 0 ] || { echo "Please run with sudo."; exit 1; }

apt-get update
apt-get install -y live-build

mkdir -p mydistro
cd mydistro

lb config \
  --distribution trixie \
  --architectures amd64 \
  --archive-areas "main contrib non-free-firmware" \
  --debian-installer none \
  --uefi-secure-boot enable \
  --image-name "linux-with-exe-files" \
  --iso-application "Linux with exe files" \
  --iso-volume "LINUX_WITH_EXE_FILES"

# Desktop (Cinnamon: taskbar + start menu), installer, apps, drivers
mkdir -p config/package-lists
cat > config/package-lists/desktop.list.chroot <<'EOF'
task-cinnamon-desktop
calamares
calamares-settings-debian
firefox-esr
libreoffice
vlc
gnome-text-editor
gnome-calculator
drawing
eog
gnome-screenshot
cheese
gnome-calendar
gnome-clocks
gnome-system-monitor
gnome-sound-recorder
thunderbird
xpad
wget
ca-certificates
flatpak
curl
virt-manager
virtinst
zenity
pkexec
qemu-system-x86
libvirt-daemon-system
ovmf
swtpm
swtpm-tools
gnome-software
gnome-software-plugin-flatpak
firmware-iwlwifi
firmware-realtek
firmware-atheros
firmware-misc-nonfree
EOF

# Wine, including 32-bit support for older .exe files
mkdir -p config/hooks/normal
cat > config/hooks/normal/0500-wine.hook.chroot <<'EOF'
#!/bin/sh
set -e
dpkg --add-architecture i386
apt-get update
DEBIAN_FRONTEND=noninteractive apt-get install -y wine wine64 wine32:i386
EOF
chmod +x config/hooks/normal/0500-wine.hook.chroot

# System name shown by the installed system
cat > config/hooks/normal/0600-name.hook.chroot <<'EOF'
#!/bin/sh
set -e
sed -i 's/^PRETTY_NAME=.*/PRETTY_NAME="Linux with exe files"/' /usr/lib/os-release
EOF
chmod +x config/hooks/normal/0600-name.hook.chroot

# Google Chrome, plus Flathub for thousands more Linux apps
cat > config/hooks/normal/0700-apps.hook.chroot <<'EOF'
#!/bin/sh
set -e
wget -O /tmp/chrome.deb https://dl.google.com/linux/direct/google-chrome-stable_current_amd64.deb
apt-get update
DEBIAN_FRONTEND=noninteractive apt-get install -y /tmp/chrome.deb
rm /tmp/chrome.deb
flatpak remote-add --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo
EOF
chmod +x config/hooks/normal/0700-apps.hook.chroot

# Brave browser, from Brave's own repository
cat > config/hooks/normal/0800-brave.hook.chroot <<'EOF'
#!/bin/sh
set -e
curl -fsSLo /usr/share/keyrings/brave-browser-archive-keyring.gpg https://brave-browser-apt-release.s3.brave.com/brave-browser-archive-keyring.gpg
curl -fsSLo /etc/apt/sources.list.d/brave-browser-release.sources https://brave-browser-apt-release.s3.brave.com/brave-browser.sources
apt-get update
DEBIAN_FRONTEND=noninteractive apt-get install -y brave-browser
EOF
chmod +x config/hooks/normal/0800-brave.hook.chroot

# "Windows Mode": runs real Windows in a virtual machine
mkdir -p config/includes.chroot/usr/share/applications
cat > config/includes.chroot/usr/share/applications/windows-mode.desktop <<'EOF'
[Desktop Entry]
Type=Application
Name=Windows Mode
Comment=Run real Windows in a virtual machine
Exec=virt-manager
Icon=virt-manager
Categories=System;
EOF

# "Windows Mode Setup": pick a Windows ISO, it does the rest
BIN=config/includes.chroot/usr/local/bin
mkdir -p "$BIN" config/includes.chroot/usr/share/applications

cat > "$BIN/windows-setup" <<'EOF'
#!/bin/bash
fail() { zenity --error --width=400 --text="$1"; exit 1; }
[ -e /dev/kvm ] || fail "Turn on virtualisation in the BIOS, then try again."
zenity --question --width=400 --text="Download a Windows 11 ISO from microsoft.com first. Have you got it?" || exit 0
ISO=$(zenity --file-selection --title="Choose your Windows 11 ISO" --file-filter="*.iso *.ISO") || exit 0
pkexec /usr/local/bin/windows-setup-root "$ISO" 2>&1 | tee /tmp/windows-setup.log |
  zenity --progress --pulsate --auto-close --no-cancel --text="Setting up Windows Mode..."
[ "${PIPESTATUS[0]}" -eq 0 ] || fail "Setup failed. Details are in /tmp/windows-setup.log"
virt-manager --connect qemu:///system --show-domain-console windows
EOF

cat > "$BIN/windows-setup-root" <<'EOF'
#!/bin/bash
set -e
systemctl enable --now libvirtd
virsh net-autostart default
virsh net-info default | grep -q '^Active:.*yes' || virsh net-start default
adduser "$(id -nu "$PKEXEC_UID")" libvirt
virsh dominfo windows >/dev/null 2>&1 && exit 0
cp -- "$1" /var/lib/libvirt/images/windows.iso
CPUS=$(nproc); [ "$CPUS" -gt 4 ] && CPUS=4
virt-install --connect qemu:///system --name windows --osinfo win11 \
  --memory 4096 --vcpus "$CPUS" --boot uefi --tpm default \
  --disk size=80,bus=sata --network network=default,model=e1000e \
  --cdrom /var/lib/libvirt/images/windows.iso --noautoconsole
EOF
chmod 755 "$BIN/windows-setup" "$BIN/windows-setup-root"

cat > config/includes.chroot/usr/share/applications/windows-setup.desktop <<'EOF'
[Desktop Entry]
Type=Application
Name=Windows Mode Setup
Exec=/usr/local/bin/windows-setup
Icon=preferences-system
Categories=Settings;
EOF

# Gaming tools (after the Wine hook has enabled 32-bit)
cat > config/hooks/normal/0900-gaming.hook.chroot <<'EOF'
#!/bin/sh
set -e
apt-get update
DEBIAN_FRONTEND=noninteractive apt-get install -y steam-installer lutris gamemode mangohud \
  mesa-vulkan-drivers mesa-vulkan-drivers:i386
EOF

# Controller logo on the Start button
ICONS=config/includes.chroot/usr/share/icons/hicolor/scalable/apps
mkdir -p "$ICONS"
cat > "$ICONS/controller-logo.svg" <<'EOF'
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 64 64">
<path fill="#3b82f6" d="M18 16h28c10 0 16 22 14 30-2 7-9 6-15-4H19c-6 10-13 11-15 4-2-8 4-30 14-30z"/>
<path stroke="#fff" stroke-width="4" d="M14 29h12M20 23v12"/>
<circle fill="#fff" cx="42" cy="32" r="3"/><circle fill="#fff" cx="49" cy="26" r="3"/>
</svg>
EOF

# Centred taskbar, dark mode
SCHEMAS=config/includes.chroot/usr/share/glib-2.0/schemas
mkdir -p "$SCHEMAS"
cat > "$SCHEMAS/99-gaming.gschema.override" <<'EOF'
[org.cinnamon]
enabled-applets=['panel1:center:0:menu@cinnamon.org:0', 'panel1:center:1:grouped-window-list@cinnamon.org:1', 'panel1:right:0:systray@cinnamon.org:2', 'panel1:right:1:notifications@cinnamon.org:3', 'panel1:right:2:network@cinnamon.org:4', 'panel1:right:3:sound@cinnamon.org:5', 'panel1:right:4:power@cinnamon.org:6', 'panel1:right:5:calendar@cinnamon.org:7']

[org.cinnamon.desktop.interface]
gtk-theme='Adwaita-dark'
EOF

cat > config/hooks/normal/0950-look.hook.chroot <<'EOF'
#!/bin/sh
set -e
python3 - <<'PYEOF'
import json
p='/usr/share/cinnamon/applets/menu@cinnamon.org/settings-schema.json'
d=json.load(open(p))
d['menu-custom']['default']=True
d['menu-icon']['default']='controller-logo'
d['menu-label']['default']=''
json.dump(d,open(p,'w'),indent=2)
PYEOF
python3 - <<'PYEOF'
import json
p='/usr/share/cinnamon/applets/grouped-window-list@cinnamon.org/settings-schema.json'
d=json.load(open(p))
d['pinned-apps']['default']=['nemo.desktop','google-chrome.desktop','brave-browser.desktop','steam.desktop','net.lutris.Lutris.desktop','windows-mode.desktop','linux-settings.desktop','distro-update.desktop']
json.dump(d,open(p,'w'),indent=2)
PYEOF
glib-compile-schemas /usr/share/glib-2.0/schemas
EOF
chmod +x config/hooks/normal/0900-gaming.hook.chroot config/hooks/normal/0950-look.hook.chroot

# Familiar names for the everyday apps
cat > config/hooks/normal/0960-names.hook.chroot <<'EOF'
#!/bin/sh
rename() {
  f="/usr/share/applications/$1.desktop"
  [ -f "$f" ] || { echo "Skipped $1"; return 0; }
  sed -i "/^\[Desktop Entry\]/,/^\[Desktop Action/{/^Name\[/d;s/^Name=.*/Name=$2/}" "$f"
}
rename nemo "File Explorer"
rename org.gnome.TextEditor "Notepad"
rename com.github.maoschanz.drawing "Paint"
rename org.gnome.eog "Photos"
rename org.gnome.Screenshot "Snipping Tool"
rename org.gnome.Cheese "Camera"
rename org.gnome.SystemMonitor "Task Manager"
rename gnome-system-monitor "Task Manager"
rename thunderbird "Mail"
rename xpad "Sticky Notes"
rename cinnamon-settings "Advanced Settings"
EOF
chmod +x config/hooks/normal/0960-names.hook.chroot

# Sidebar-style Settings app
mkdir -p config/includes.chroot/usr/local/bin config/includes.chroot/usr/share/applications
cat > config/includes.chroot/usr/local/bin/linux-settings <<'EOF'
#!/usr/bin/python3
import subprocess, gi
gi.require_version("Gtk", "3.0")
from gi.repository import Gtk

PAGES = {
    "System": [("Display", "display"), ("Sound", "sound"), ("Power", "power"), ("About", "info")],
    "Devices": [("Mouse", "mouse"), ("Keyboard", "keyboard")],
    "Network": [("Network and Wi-Fi", "network")],
    "Personalisation": [("Background", "backgrounds"), ("Themes", "themes"), ("Taskbar", "panel")],
    "Apps": [("Default apps", "default")],
    "Accounts": [("Your account", "user")],
}

win = Gtk.Window(title="Settings")
win.set_default_size(720, 460)
win.connect("destroy", Gtk.main_quit)
stack = Gtk.Stack()
for name, items in PAGES.items():
    box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=8, margin=20)
    head = Gtk.Label(xalign=0)
    head.set_markup(f"<span size='xx-large' weight='bold'>{name}</span>")
    box.add(head)
    for label, module in items:
        b = Gtk.Button(label=label)
        b.connect("clicked", lambda _, m=module: subprocess.Popen(["cinnamon-settings", m]))
        box.add(b)
    stack.add_titled(box, name, name)
row = Gtk.Box()
row.pack_start(Gtk.StackSidebar(stack=stack), False, False, 0)
row.pack_start(stack, True, True, 0)
win.add(row)
win.show_all()
Gtk.main()
EOF
chmod 755 config/includes.chroot/usr/local/bin/linux-settings
cat > config/includes.chroot/usr/share/applications/linux-settings.desktop <<'EOF'
[Desktop Entry]
Type=Application
Name=Settings
Exec=/usr/local/bin/linux-settings
Icon=preferences-system
Categories=Settings;
EOF

# "Update" button: updates software, then runs update.sh from your GitHub repo
BIN=config/includes.chroot/usr/local/bin
mkdir -p "$BIN" config/includes.chroot/usr/share/applications

cat > "$BIN/distro-update-root" <<'EOF'
#!/bin/bash
set -e
export DEBIAN_FRONTEND=noninteractive
apt-get update
apt-get -y full-upgrade
flatpak update -y
REPO="@REPO@"
[ -n "$REPO" ] || exit 0
TMP=$(mktemp)
curl -fsSL "https://raw.githubusercontent.com/$REPO/main/update.sh" -o "$TMP"
bash "$TMP"
rm -f "$TMP"
EOF
sed -i "s|@REPO@|${REPO:-}|" "$BIN/distro-update-root"

cat > "$BIN/distro-update" <<'EOF'
#!/bin/bash
pkexec /usr/local/bin/distro-update-root 2>&1 | tee /tmp/distro-update.log |
  zenity --progress --pulsate --auto-close --no-cancel --text="Updating..."
if [ "${PIPESTATUS[0]}" -eq 0 ]; then
  zenity --info --text="Update finished. Restart to apply everything."
else
  zenity --error --text="Update failed. Details are in /tmp/distro-update.log"
fi
EOF
chmod 755 "$BIN/distro-update" "$BIN/distro-update-root"

cat > config/includes.chroot/usr/share/applications/distro-update.desktop <<'EOF'
[Desktop Entry]
Type=Application
Name=Update
Exec=/usr/local/bin/distro-update
Icon=system-software-update
Categories=System;
EOF

# Double-click .exe / .msi to run it
APPS=config/includes.chroot/usr/share/applications
XDG=config/includes.chroot/etc/xdg
mkdir -p "$APPS" "$XDG"

cat > "$APPS/run-exe.desktop" <<'EOF'
[Desktop Entry]
Type=Application
Name=Run Windows Program
Exec=wine start /unix %f
Icon=wine
NoDisplay=true
MimeType=application/x-ms-dos-executable;application/x-msdownload;application/x-msdos-program;application/vnd.microsoft.portable-executable;application/x-msi;
EOF

{
  echo "[Default Applications]"
  for t in x-ms-dos-executable x-msdownload x-msdos-program vnd.microsoft.portable-executable x-msi; do
    echo "application/$t=run-exe.desktop"
  done
} > "$XDG/mimeapps.list"

lb build

echo "Done. Your ISO is in: $(pwd)"
ls -lh ./*.iso
