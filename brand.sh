#!/usr/bin/env bash
# neuroUI setup: auto-installs its own deps, checks for a display,
# offers a desktop install if none, then runs the zenity checklist -> pkexec -> task runner
set -euo pipefail
SELF="$(readlink -f "$0")"

# ---------- config ----------
ICON_URL="https://raw.githubusercontent.com/neuroticorchid/an-empty-repository/main/neuroUI/icon.png"
HOME_URL_NEURO="https://orchidsheart.vercel.app/neuroUI"
DEB_KARAOKE="https://github.com/AferilVT/neuro-karaoke-wrapper/releases/latest/download/Neuro.Karaoke.Player-x86_64.deb"
DEB_OPENTUBEX="https://github.com/OpenTubeX/OpenTubeX/releases/download/v0.39.2-beta/opentubex_0.39.2_beta_amd64.deb"
OSU_URL="https://github.com/ppy/osu/releases/download/2026.1231.0-lazer/osu.AppImage"

# ---------- tasks (run as root) ----------
task_brand() {
  local icon="$WORK/icon.png"
  curl -fsSL "$ICON_URL" -o "$icon"
  install -Dm644 "$icon" /usr/share/icons/hicolor/256x256/apps/neuroui.png
  install -Dm644 "$icon" /usr/share/pixmaps/neuroui-logo.png
  command -v gtk-update-icon-cache >/dev/null && \
    gtk-update-icon-cache -q -t -f /usr/share/icons/hicolor || true

  local osr; osr="$(readlink -f /etc/os-release)"
  set_kv() {
    if grep -q "^$1=" "$osr"; then sed -i "s|^$1=.*|$1=\"$2\"|" "$osr"
    else echo "$1=\"$2\"" >> "$osr"; fi
  }
  set_kv HOME_URL "$HOME_URL_NEURO"
  set_kv LOGO "neuroui"
}

task_graphics() {
  for f in /etc/apt/sources.list.d/debian.sources /etc/apt/sources.list; do
    [[ -f "$f" ]] || continue
    sed -i -E '/^Components:/ { /non-free-firmware/! s/^Components:(.*)$/Components:\1 contrib non-free non-free-firmware/ }' "$f"
    sed -i -E '/^deb /{/non-free-firmware/! s/(main)/\1 contrib non-free non-free-firmware/}' "$f"
  done
  apt-get update
  apt-get install -y "linux-headers-$(dpkg --print-architecture)" \
    firmware-misc-nonfree nvidia-driver nvidia-smi
  dkms autoinstall || true
  update-initramfs -u -k all
}

task_apps() {
  curl -fL --retry 3 -o "$WORK/karaoke.deb"   "$DEB_KARAOKE"
  curl -fL --retry 3 -o "$WORK/opentubex.deb" "$DEB_OPENTUBEX"
  curl -fL --retry 3 -o "$WORK/osu.AppImage"  "$OSU_URL"

  apt-get install -y libfuse2t64 ca-certificates "$WORK/karaoke.deb" "$WORK/opentubex.deb"

  install -d /opt/osu-lazer
  install -m755 "$WORK/osu.AppImage" /opt/osu-lazer/osu.AppImage
  ln -sf /opt/osu-lazer/osu.AppImage /usr/local/bin/osu-lazer
  cat > /usr/share/applications/osu-lazer.desktop <<'EOF'
[Desktop Entry]
Type=Application
Name=osu! (lazer)
Exec=/opt/osu-lazer/osu.AppImage %U
Icon=applications-games
Categories=Game;
Terminal=false
EOF
  update-desktop-database /usr/share/applications 2>/dev/null || true
}

# ---------- root runner (invoked via pkexec or sudo) ----------
if [[ "${1:-}" == "--run" ]]; then
  shift
  [[ $EUID -eq 0 ]] || { echo "must run as root" >&2; exit 1; }
  export DEBIAN_FRONTEND=noninteractive
  WORK="$(mktemp -d)"
  trap 'rm -rf "$WORK"' EXIT
  for t in "$@"; do
    echo "== running: $t"
    "task_$t"
    echo "== done: $t"
  done
  echo "ALL TASKS FINISHED. Reboot to load the driver and branding."
  exit 0
fi

# ---------- GUI dependency bootstrap (non-root) ----------
if [[ $EUID -ne 0 ]]; then
  NEEDED_PKGS=(zenity curl ca-certificates polkitd pkexec)
  missing_pkgs=()
  for p in "${NEEDED_PKGS[@]}"; do
    dpkg -s "$p" >/dev/null 2>&1 || missing_pkgs+=("$p")
  done

  if (( ${#missing_pkgs[@]} )); then
    if [[ ! -f "$SELF" ]]; then
      echo "Script is running from a pipe and can't restart itself." >&2
      echo "Save it first: curl -fsSL URL -o brand.sh && bash brand.sh" >&2
      exit 1
    fi
    echo "Installing missing GUI dependencies: ${missing_pkgs[*]}"
    if command -v pkexec >/dev/null; then ELEV=(pkexec); else ELEV=(sudo); fi
    "${ELEV[@]}" env DEBIAN_FRONTEND=noninteractive sh -c \
      'apt-get update && apt-get install -y "$@"' _ "${missing_pkgs[@]}"
    exec bash "$SELF" "$@"
  fi
fi

# ---------- display check / desktop fallback (non-root) ----------
has_display() { [[ -n "${DISPLAY:-}" || -n "${WAYLAND_DISPLAY:-}" ]]; }

if [[ $EUID -ne 0 ]] && ! has_display; then
  if [[ ! -t 0 ]]; then
    echo "No graphical session and no terminal to ask. Run this from a TTY." >&2
    exit 1
  fi

  echo "No graphical session found."
  echo "  1) Install a desktop now (needs sudo). Reboot, log in, then run this again."
  echo "  2) Run the setup in the terminal without the GUI."
  echo "  3) Quit"
  read -rp "Choice [1-3]: " choice

  case "$choice" in
    1)
      read -rp "Desktop package (e.g. kde-plasma-desktop, task-xfce-desktop): " desk_pkg
      [[ -n "$desk_pkg" ]] || { echo "No package given." >&2; exit 1; }
      sudo env DEBIAN_FRONTEND=noninteractive apt-get update
      sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y "$desk_pkg" sddm
      sudo systemctl set-default graphical.target
      echo "Desktop installed. Reboot, log in, then run: bash $SELF"
      exit 0
      ;;
    2)
      echo "Run: sudo bash $SELF --run brand apps graphics"
      exit 0
      ;;
    *) exit 0 ;;
  esac
fi

# ---------- GUI ----------
CHOICES="$(zenity --list --checklist \
  --title="neuroUI Setup" \
  --text="Choose what to apply:" \
  --width=520 --height=300 \
  --column="Pick" --column="ID" --column="Task" \
  --hide-column=2 --print-column=2 --separator=" " \
  TRUE  brand    "Branding: distro icon + website" \
  TRUE  apps     "Apps: Neuro Karaoke, OpenTubeX, osu! lazer" \
  FALSE graphics "Graphics: NVIDIA driver + kernel headers")" || exit 0

[[ -n "$CHOICES" ]] || exit 0

pkexec bash "$SELF" --run $CHOICES 2>&1 | \
  zenity --text-info --title="neuroUI Setup Log" \
         --width=760 --height=480 --font="monospace 10" 2>/dev/null || true
