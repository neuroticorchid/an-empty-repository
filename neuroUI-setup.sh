#!/usr/bin/env bash
set -euo pipefail

ICON_BLOB_URL="https://github.com/neuroticorchid/an-empty-repository/blob/d0913da4515a7714f436ff51a146df0458788df6/neuroUI/icon.png"
ICON_RAW_URL="https://raw.githubusercontent.com/neuroticorchid/an-empty-repository/d0913da4515a7714f436ff51a146df0458788df6/neuroUI/icon.png"
BRAND_NAME="neuroUI"
NEURO_DIR="${HOME}/.local/share/neuroUI"
ICON_DEST="${NEURO_DIR}/icon.png"
SCRIPT_PATH="$(readlink -f "$0")"

log()  { printf '\033[1;36m[neuroUI]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[WARN]\033[0m %s\n' "$*"; }

detect_distro() {
  DISTRO_ID="unknown"
  DISTRO_NAME="Unknown"
  if [[ -r /etc/os-release ]]; then
    # shellcheck disable=SC1091
    source /etc/os-release
    DISTRO_ID="${ID:-unknown}"
    DISTRO_NAME="${PRETTY_NAME:-$DISTRO_ID}"
  fi
}

detect_nvidia_bus() {
  lspci -Dn 2>/dev/null | awk '$2 ~ /^03/ && $3 ~ /^10de:/ {print $1; exit}' | sed 's/^0000://'
}

detect_nvidia_driver() {
  local bus drv
  bus="$(detect_nvidia_bus)"
  if [[ -n "$bus" ]]; then
    drv="$(lspci -nnk -s "$bus" 2>/dev/null | awk -F': ' '/Kernel driver in use/ {print $2; exit}')"
  else
    drv="$(lspci -nnk -d 10de: 2>/dev/null | awk -F': ' '/Kernel driver in use/ {print $2; exit}')"
  fi
  printf '%s' "${drv:-none}"
}

# ---------------------------------------------------------------------------
# 1. X11 xrandr 768p -> 1080p (mode attempt + safe scaling fallback)
# ---------------------------------------------------------------------------
setup_display() {
  log "Checking display server and xrandr..."
  if [[ "${XDG_SESSION_TYPE:-}" == "wayland" ]] || [[ -z "${DISPLAY:-}" ]]; then
    warn "Wayland or no DISPLAY detected. xrandr requires X11; skipping."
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
    xrandr --output "$output" --auto --scale 1.4055x1.40625 || true
  fi
  set -e
}

# ---------------------------------------------------------------------------
# 2. Identity / distro detection, URL grep check, neuroUI + KDE branding
# ---------------------------------------------------------------------------
setup_identity_and_branding() {
  detect_distro
  log "Distro: ${DISTRO_NAME} (id=${DISTRO_ID})"

  mkdir -p "$NEURO_DIR" "${HOME}/.config"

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
    warn "Downloaded file is missing or not a PNG."
  fi

  cat > "${NEURO_DIR}/branding.conf" <<EOF
BRAND_NAME=${BRAND_NAME}
DISTRO_ID=${DISTRO_ID}
DISTRO_NAME="${DISTRO_NAME}"
ICON_PATH=${ICON_DEST}
EOF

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
Comment=neuroUI desktop identity (${DISTRO_NAME})
Icon=${ICON_DEST}
X-KDE-autostart-phase=1
EOF
}

# ---------------------------------------------------------------------------
# 3. Auto-install GPU drivers (Intel / AMD / NVIDIA incl. GM108M Maxwell)
# ---------------------------------------------------------------------------
install_gpu_drivers() {
  detect_distro
  if ! command -v lspci >/dev/null 2>&1; then
    warn "lspci not installed; attempting to install pciutils first..."
    case "$DISTRO_ID" in
      debian|ubuntu|mint|pop) sudo apt-get update && sudo apt-get install -y pciutils ;;
      arch|endeavouros|manjaro|cachyos) sudo pacman -S --needed --noconfirm pciutils ;;
    esac
  fi

  local vga_info
  vga_info="$(lspci -nn | grep -E 'VGA|3D|Display' || true)"
  log "Detected GPU hardware:"
  printf '%s\n' "$vga_info"

  # Base Mesa / Vulkan packages per distro
  case "$DISTRO_ID" in
    debian|ubuntu|mint|pop)
      sudo apt-get update
      if printf '%s' "$vga_info" | grep -qiE 'Intel'; then
        log "Installing Intel Mesa/Vulkan/VA-API drivers..."
        sudo apt-get install -y mesa-vulkan-drivers intel-media-va-driver || true
      fi
      if printf '%s' "$vga_info" | grep -qiE 'AMD|ATI|Radeon'; then
        log "Installing AMD Mesa/Vulkan/firmware drivers..."
        sudo apt-get install -y mesa-vulkan-drivers firmware-amd-graphics || true
      fi
      if printf '%s' "$vga_info" | grep -qiE 'NVIDIA'; then
        if printf '%s' "$vga_info" | grep -qiE 'GTX (750|950|960|970|980|980 Ti)|930MX|940MX|GM107|GM108|GM200|GM204|GM206|Quadro M'; then
          log "Detected Maxwell-era NVIDIA GPU (e.g., GM108M / 930MX)."
        fi
        # Ensure mesa-utils & nvidia-detect if available; keep nouveau working cleanly
        sudo apt-get install -y mesa-utils || true
        if apt-cache show nvidia-detect >/dev/null 2>&1; then
          sudo apt-get install -y nvidia-detect
          nvidia-detect || true
        else
          warn "nvidia-detect not in current apt repos (check non-free / non-free-firmware components in /etc/apt/sources.list)."
        fi
        log "Current NVIDIA kernel driver in use: $(detect_nvidia_driver)"
        if [[ "$(detect_nvidia_driver)" == "none" ]] && apt-cache show nvidia-driver >/dev/null 2>&1; then
          log "Installing Debian nvidia-driver..."
          sudo apt-get install -y nvidia-driver firmware-misc-nonfree || warn "nvidia-driver install failed; keeping open-source driver."
        fi
      fi
      ;;
    arch|endeavouros|manjaro|cachyos)
      if printf '%s' "$vga_info" | grep -qiE 'Intel'; then
        log "Installing Intel Mesa/Vulkan drivers..."
        sudo pacman -S --needed --noconfirm mesa vulkan-intel || true
      fi
      if printf '%s' "$vga_info" | grep -qiE 'AMD|ATI|Radeon'; then
        log "Installing AMD Mesa/Vulkan/firmware drivers..."
        sudo pacman -S --needed --noconfirm mesa vulkan-radeon linux-firmware || true
      fi
      if printf '%s' "$vga_info" | grep -qiE 'NVIDIA'; then
        log "Installing NVIDIA drivers (DKMS + utils)..."
        sudo pacman -S --needed --noconfirm nvidia-dkms nvidia-utils || warn "nvidia-dkms failed; check AUR legacy branch for Maxwell."
      fi
      ;;
    *)
      warn "Non-Debian/Arch distro (${DISTRO_ID}): install GPU drivers using your distro's official repositories."
      ;;
  esac
}

# ---------------------------------------------------------------------------
# 4. Install & configure fish shell + neuroUI GPU offload aliases
# ---------------------------------------------------------------------------
setup_fish() {
  detect_distro
  if ! command -v fish >/dev/null 2>&1; then
    log "Installing fish shell for ${DISTRO_ID}..."
    case "$DISTRO_ID" in
      debian|ubuntu|mint|pop) sudo apt-get update && sudo apt-get install -y fish ;;
      arch|endeavouros|manjaro|cachyos) sudo pacman -S --needed --noconfirm fish ;;
      *)
        warn "Unsupported distro (${DISTRO_ID}) for auto-installing fish."
        return 1
        ;;
    esac
  else
    log "fish is already installed: $(fish --version)"
  fi

  local fish_bin fish_conf
  fish_bin="$(command -v fish)"
  fish_conf="${HOME}/.config/fish/config.fish"
  mkdir -p "$(dirname "$fish_conf")"
  touch "$fish_conf"

  if ! grep -q "# >>> neuroUI >>>" "$fish_conf"; then
    cat >> "$fish_conf" <<EOF

# >>> neuroUI >>>
set -gx NEUROUI_SCRIPT "${SCRIPT_PATH}"
alias gpu-status="\$NEUROUI_SCRIPT status"
alias gpu-intel="\$NEUROUI_SCRIPT intel"
alias gpu-nvidia="\$NEUROUI_SCRIPT nvidia"
set -g fish_greeting "neuroUI ready — fish shell active"
# <<< neuroUI <<<
EOF
    log "Added neuroUI GPU aliases to ${fish_conf}"
  else
    log "neuroUI block already present in ${fish_conf}"
  fi

  if ! grep -qx "$fish_bin" /etc/shells 2>/dev/null; then
    log "Adding ${fish_bin} to /etc/shells..."
    printf '%s\n' "$fish_bin" | sudo tee -a /etc/shells >/dev/null
  fi

  if [[ "${SHELL:-}" != "$fish_bin" ]]; then
    log "Changing default shell to ${fish_bin}..."
    chsh -s "$fish_bin" || warn "chsh failed; run manually: chsh -s ${fish_bin}"
    log "Log out and back in (or run 'exec fish') to start using fish."
  else
    log "fish is already your default shell."
  fi
}

# ---------------------------------------------------------------------------
# GPU status & per-app offload helpers
# ---------------------------------------------------------------------------
gpu_status() {
  log "GPU devices and bound kernel drivers:"
  lspci -nnk | grep -A3 -E 'VGA|3D' || warn "No VGA/3D devices found."
  echo

  if command -v glxinfo >/dev/null 2>&1; then
    log "Default OpenGL renderer (Intel):"
    glxinfo | grep -E "OpenGL vendor|OpenGL renderer" || true
    echo
    log "Offload OpenGL renderer (DRI_PRIME=1):"
    DRI_PRIME=1 glxinfo | grep -E "OpenGL vendor|OpenGL renderer" || warn "DRI_PRIME=1 query failed."
  fi

  if command -v nvidia-smi >/dev/null 2>&1; then
    echo
    log "NVIDIA SMI status:"
    nvidia-smi --query-gpu=name,driver_version,memory.used,memory.total,utilization.gpu --format=csv,noheader \
      || warn "nvidia-smi failed."
  fi
}

run_intel() {
  [[ $# -eq 0 ]] && { warn "Usage: $0 intel <command...>"; exit 1; }
  log "Running on Intel iGPU: $*"
  exec env __NV_PRIME_RENDER_OFFLOAD=0 DRI_PRIME=0 "$@"
}

run_nvidia() {
  [[ $# -eq 0 ]] && { warn "Usage: $0 nvidia <command...>"; exit 1; }
  local drv
  drv="$(detect_nvidia_driver)"
  case "$drv" in
    nvidia)
      log "NVIDIA proprietary driver — PRIME render offload: $*"
      exec env __NV_PRIME_RENDER_OFFLOAD=1 __GLX_VENDOR_LIBRARY_NAME=nvidia __VK_LAYER_NV_optimus=NVIDIA_only "$@"
      ;;
    nouveau)
      log "nouveau driver — DRI_PRIME=1 offload: $*"
      exec env DRI_PRIME=1 "$@"
      ;;
    *)
      warn "No active NVIDIA driver bound (current: ${drv})."
      exit 1
      ;;
  esac
}

# ---------------------------------------------------------------------------
# CLI router
# ---------------------------------------------------------------------------
case "${1:-all}" in
  all|setup)
    setup_display
    setup_identity_and_branding
    install_gpu_drivers
    setup_fish
    log "Done."
    ;;
  status)
    gpu_status
    ;;
  intel)
    shift
    run_intel "$@"
    ;;
  nvidia)
    shift
    run_nvidia "$@"
    ;;
  fish)
    setup_fish
    ;;
  *)
    cat <<EOF
Usage: $0 [command]

Commands:
  all | setup          Run full setup (xrandr, branding, auto-install GPU drivers, fish)
  status               Show lspci VGA/3D controllers, active driver, and OpenGL renderers
  intel <cmd...>       Force a command onto the Intel iGPU
  nvidia <cmd...>      Offload a command onto the NVIDIA GPU (nvidia or nouveau)
  fish                 Install and configure fish shell only
EOF
    exit 1
    ;;
esac
