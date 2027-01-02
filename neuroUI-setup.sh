#!/usr/bin/env bash
set -euo pipefail

ICON_BLOB_URL="https://github.com/neuroticorchid/an-empty-repository/blob/d0913da4515a7714f436ff51a146df0458788df6/neuroUI/icon.png"
ICON_RAW_URL="https://raw.githubusercontent.com/neuroticorchid/an-empty-repository/d0913da4515a7714f436ff51a146df0458788df6/neuroUI/icon.png"
BRAND_NAME="neuroUI"
NEURO_DIR="${HOME}/.local/share/neuroUI"
ICON_DEST="${NEURO_DIR}/icon.png"

log()  { printf '\033[1;36m[neuroUI]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[WARN]\033[0m %s\n' "$*"; }

# ---------------------------------------------------------------------------
# 1. X11 xrandr 768p -> 1080p (mode attempt + safe scaling fallback)
# ---------------------------------------------------------------------------
setup_display() {
  log "Checking display server and xrandr..."
  if [[ "${XDG_SESSION_TYPE:-}" == "wayland" ]] || [[ -z "${DISPLAY:-}" ]]; then
    warn "Wayland or no DISPLAY detected. xrandr overclock/scaling requires X11; skipping xrandr."
    return 0
  fi
  command -v xrandr >/dev/null 2>&1 || { warn "xrandr not found; skipping."; return 0; }

  local output
  output="$(xrandr --query | awk '/ connected/ {print $1; exit}')"
  if [[ -z "$output" ]]; then
    warn "No connected xrandr output found."
    return 0
  fi

  log "Target output: ${output}"
  local mode_name="1920x1080_60.00"
  local modeline="173.00 1920 2048 2248 2576 1080 1083 1088 1120 -hsync +vsync"

  if command -v cvt >/dev/null 2>&1; then
    local cvt_line
    cvt_line="$(cvt 1920 1080 60 | awk '/Modeline/ {sub(/^.*Modeline /,""); print}')"
    if [[ -n "$cvt_line" ]]; then
      mode_name="$(printf '%s' "$cvt_line" | awk '{gsub(/"/,""); print $1}')"
      modeline="$(printf '%s' "$cvt_line" | cut -d' ' -f2-)"
    fi
  fi

  set +e
  xrandr --newmode "$mode_name" $modeline 2>/dev/null
  xrandr --addmode "$output" "$mode_name" 2>/dev/null
  if xrandr --output "$output" --mode "$mode_name" 2>/dev/null; then
    log "Applied native/overclocked mode ${mode_name} on ${output}."
  else
    warn "Panel rejected 1080p mode; falling back to --scale (1920x1080 virtual framebuffer)."
    # Adjust 1366x768 -> 1920x1080 ratio if needed
    xrandr --output "$output" --auto --scale 1.4055x1.40625 || true
  fi
  set -e
}

# ---------------------------------------------------------------------------
# 2. Identity / distro detection, URL grep check, neuroUI + KDE branding
# ---------------------------------------------------------------------------
setup_identity_and_branding() {
  log "Detecting OS identity..."
  local distro_id="unknown" distro_name="Unknown"
  if [[ -r /etc/os-release ]]; then
    # shellcheck disable=SC1091
    source /etc/os-release
    distro_id="${ID:-unknown}"
    distro_name="${PRETTY_NAME:-$distro_id}"
  fi
  log "Distro: ${distro_name} (id=${distro_id})"

  mkdir -p "$NEURO_DIR" "${HOME}/.config"

  # Literal "grep" check against the blob URL string as requested, then fetch raw PNG
  if printf '%s\n' "$ICON_BLOB_URL" | grep -q "neuroticorchid/an-empty-repository"; then
    log "Matched neuroUI icon URL pattern; fetching raw asset..."
  fi

  if command -v curl >/dev/null 2>&1; then
    curl -fsSL "$ICON_RAW_URL" -o "$ICON_DEST" || warn "Failed to download icon.png."
  elif command -v wget >/dev/null 2>&1; then
    wget -qO "$ICON_DEST" "$ICON_RAW_URL" || warn "Failed to download icon.png."
  else
    warn "Neither curl nor wget found; cannot download icon.png."
  fi

  if [[ -s "$ICON_DEST" ]] && file "$ICON_DEST" 2>/dev/null | grep -qi 'PNG'; then
    log "Saved valid PNG icon to ${ICON_DEST}"
  else
    warn "Downloaded file is missing or not a PNG (check repo visibility/path)."
  fi

  # Write neuroUI branding metadata
  cat > "${NEURO_DIR}/branding.conf" <<EOF
BRAND_NAME=${BRAND_NAME}
DISTRO_ID=${distro_id}
DISTRO_NAME="${distro_name}"
ICON_PATH=${ICON_DEST}
EOF

  # KDE Plasma branding hints (backup first if present)
  local kdeglobals="${HOME}/.config/kdeglobals"
  if [[ -f "$kdeglobals" ]]; then
    cp -n "$kdeglobals" "${kdeglobals}.neuroUI.bak" || true
  fi
  if command -v kwriteconfig6 >/dev/null 2>&1; then
    kwriteconfig6 --file kdeglobals --group General --key Name "$BRAND_NAME" || true
    kwriteconfig6 --file kdeglobals --group Icons --key Theme "breeze" || true
  elif command -v kwriteconfig5 >/dev/null 2>&1; then
    kwriteconfig5 --file kdeglobals --group General --key Name "$BRAND_NAME" || true
  fi

  cat > "${HOME}/.config/neuroUI-kde.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=${BRAND_NAME}
Comment=neuroUI desktop identity (${distro_name})
Icon=${ICON_DEST}
X-KDE-autostart-phase=1
EOF

  case "$distro_id" in
    debian|ubuntu|mint|pop)
      log "Debian-family notes: update /etc/hostname & /etc/hosts manually with sudo if changing system identity."
      ;;
    arch|endeavouros|manjaro|cachyos)
      log "Arch-family notes: use 'sudo hostnamectl set-hostname neuroUI' if you want hostname branding."
      ;;
    *)
      log "Other distro (${distro_id}): wrote user-level ${BRAND_NAME} branding under ${NEURO_DIR}."
      ;;
  esac
}

# ---------------------------------------------------------------------------
# 3. GPU detection & driver helper (including Maxwell-era checks)
# ---------------------------------------------------------------------------
setup_gpu_drivers() {
  log "Detecting GPU hardware..."
  if ! command -v lspci >/dev/null 2>&1; then
    warn "lspci not installed; cannot inspect PCI GPUs."
    return 0
  fi

  local vga_info
  vga_info="$(lspci -nn | grep -E 'VGA|3D|Display' || true)"
  printf '%s\n' "$vga_info"

  local distro_id="unknown"
  [[ -r /etc/os-release ]] && source /etc/os-release && distro_id="${ID:-unknown}"

  local install_drivers="${INSTALL_GPU_DRIVERS:-0}"

  if printf '%s' "$vga_info" | grep -qiE 'NVIDIA'; then
    local is_maxwell=0
    # Common Maxwell-era hints (GTX 750/900 series, Quadro M-series)
    if printf '%s' "$vga_info" | grep -qiE 'GTX (750|950|960|970|980|980 Ti)|GM107|GM200|GM204|GM206|Quadro M'; then
      is_maxwell=1
    fi

    if [[ "$is_maxwell" -eq 1 ]]; then
      log "Detected Maxwell-era NVIDIA GPU. Check your distro's current legacy/580-or-older branch before installing."
    else
      log "Detected NVIDIA GPU."
    fi

    case "$distro_id" in
      debian|ubuntu)
        log "Debian/Ubuntu command hint: sudo apt update && sudo ubuntu-drivers autoinstall (or nvidia-detect)"
        if [[ "$install_drivers" == "1" ]]; then
          sudo apt-get update && sudo apt-get install -y nvidia-detect
          nvidia-detect || true
        fi
        ;;
      arch|endeavouros)
        log "Arch command hint: check nvidia vs nvidia-open vs AUR legacy (e.g. nvidia-580xx-dkms / nvidia-470xx-dkms if applicable)."
        if [[ "$install_drivers" == "1" ]]; then
          sudo pacman -Syu --needed nvidia-dkms nvidia-utils
        fi
        ;;
      *)
        warn "Non-Debian/Arch distro: install NVIDIA drivers via your distro's official repo or RPM Fusion/NixOS module."
        ;;
    esac
  elif printf '%s' "$vga_info" | grep -qiE 'AMD|ATI|Radeon'; then
    log "Detected AMD GPU (usually covered in-kernel by amdgpu + Mesa)."
    case "$distro_id" in
      debian|ubuntu) [[ "$install_drivers" == "1" ]] && sudo apt-get install -y mesa-vulkan-drivers firmware-amd-graphics ;;
      arch|endeavouros) [[ "$install_drivers" == "1" ]] && sudo pacman -S --needed mesa vulkan-radeon linux-firmware ;;
    esac
  elif printf '%s' "$vga_info" | grep -qiE 'Intel'; then
    log "Detected Intel GPU (usually covered in-kernel + Mesa)."
    case "$distro_id" in
      debian|ubuntu) [[ "$install_drivers" == "1" ]] && sudo apt-get install -y mesa-vulkan-drivers intel-media-va-driver ;;
      arch|endeavouros) [[ "$install_drivers" == "1" ]] && sudo pacman -S --needed mesa vulkan-intel ;;
    esac
  fi
}

setup_display
setup_identity_and_branding
setup_gpu_drivers
log "Done."
