#!/usr/bin/env bash
# neuroUI-brand.sh
# Applies neuroUI OS branding while preserving Debian / Arch / base distro identity
# Run with sudo!

set -euo pipefail

if [ "${EUID:-$(id -u)}" -ne 0 ]; then
  echo ":: Please run as sudo! (◕‿◕✿)"
  exit 1
fi

BACKUP_DIR="/var/backups/neuroUI"
OS_RELEASE="/etc/os-release"
LSB_RELEASE="/etc/lsb-release"
ICON_SRC="/tmp/neuroui-icon.png"
ICON_DEST="/usr/share/pixmaps/neuroui.png"
KDE_LOGO_DEST="/usr/share/plasma/look-and-feel/org.kde.breezedark.desktop/contents/assets/logo.png"

mkdir -p "$BACKUP_DIR"

# --- Preserve original identity on first run ---
if [ ! -f "$BACKUP_DIR/os-release.orig" ] && [ -e "$OS_RELEASE" ]; then
  cp -L "$OS_RELEASE" "$BACKUP_DIR/os-release.orig"
fi
if [ ! -f "$BACKUP_DIR/lsb-release.orig" ] && [ -e "$LSB_RELEASE" ]; then
  cp -L "$LSB_RELEASE" "$BACKUP_DIR/lsb-release.orig"
fi

# Read base distro from backup first (so re-runs don't see "neuroUI")
BASE_ID=""
BASE_ID_LIKE=""
BASE_VERSION_CODENAME=""
BASE_PRETTY_NAME=""

if [ -f "$BACKUP_DIR/os-release.orig" ]; then
  # shellcheck disable=SC1091
  . "$BACKUP_DIR/os-release.orig"
  BASE_ID="${ID:-}"
  BASE_ID_LIKE="${ID_LIKE:-}"
  BASE_VERSION_CODENAME="${VERSION_CODENAME:-}"
  BASE_PRETTY_NAME="${PRETTY_NAME:-}"
fi

# Fallback markers if os-release wasn't clear
if [ -z "$BASE_ID" ] || [ "$BASE_ID" = "neuroui" ]; then
  if [ -f /etc/debian_version ]; then
    BASE_ID="debian"
  elif [ -f /etc/arch-release ]; then
    BASE_ID="arch"
  else
    BASE_ID="linux"
  fi
fi

case "$BASE_ID" in
  debian|ubuntu|mint|pop)
    FAMILY="debian"
    OUT_ID="debian"
    OUT_ID_LIKE="debian"
    BASE_LABEL="Debian GNU/Linux"
    DOC_URL="https://www.debian.org/doc/"
    SUPPORT_URL="https://www.debian.org/support/"
    BUILD_ID="${BASE_VERSION_CODENAME:-trixie}"
    ANSI_COLOR="1;31"
    ;;
  arch|endeavouros|manjaro|cachyos)
    FAMILY="arch"
    OUT_ID="arch"
    OUT_ID_LIKE="arch"
    BASE_LABEL="Arch Linux"
    DOC_URL="https://wiki.archlinux.org/"
    SUPPORT_URL="https://bbs.archlinux.org/"
    BUILD_ID="rolling"
    ANSI_COLOR="38;2;23;147;209"
    ;;
  *)
    FAMILY="other"
    OUT_ID="${BASE_ID}"
    OUT_ID_LIKE="${BASE_ID_LIKE:-$BASE_ID}"
    BASE_LABEL="${BASE_PRETTY_NAME:-$BASE_ID}"
    DOC_URL="https://orchidneurons.neocities.org"
    SUPPORT_URL="https://github.com/neuroticorchid"
    BUILD_ID="${BASE_VERSION_CODENAME:-rolling}"
    ANSI_COLOR="38;2;23;147;209"
    ;;
esac

echo ":: Detected base family: $FAMILY (ID=$OUT_ID)"
echo ":: Fetching neuroUI icon from GitHub..."
curl -fsSL "https://raw.githubusercontent.com/neuroticorchid/an-empty-repository/main/neuroUI/icon.png" -o "$ICON_SRC"

echo ":: Applying neuroUI branding..."

# --- /etc/os-release (keep real symlink target if present) ---
OS_TARGET="$(readlink -f "$OS_RELEASE" 2>/dev/null || echo "$OS_RELEASE")"
cat <<EOF > "$OS_TARGET"
NAME="neuroUI"
PRETTY_NAME="neuroUI (${BASE_LABEL})"
ID=${OUT_ID}
ID_LIKE=${OUT_ID_LIKE}
BUILD_ID=${BUILD_ID}
ANSI_COLOR="${ANSI_COLOR}"
HOME_URL="https://orchidneurons.neocities.org"
DOCUMENTATION_URL="${DOC_URL}"
SUPPORT_URL="${SUPPORT_URL}"
BUG_REPORT_URL="https://github.com/neuroticorchid"
LOGO=neuroui
EOF

# --- /etc/lsb-release ---
cat <<EOF > "$LSB_RELEASE"
DISTRIB_ID=neuroUI
DISTRIB_RELEASE=${BUILD_ID}
DISTRIB_DESCRIPTION="neuroUI (based on ${BASE_LABEL})"
EOF

# --- Copy icon ---
cp "$ICON_SRC" "$ICON_DEST"
echo ":: Icon copied to $ICON_DEST"

# --- KDE About This System logo ---
if [ -f "$KDE_LOGO_DEST" ]; then
  cp "$ICON_SRC" "$KDE_LOGO_DEST"
  echo ":: KDE logo replaced"
else
  echo ":: KDE logo path not found, skipping (non-critical)"
fi

# --- Global Command Availability (safe non-recursive wrapper) ---
echo ":: Setting up 'neuroui' command globally..."

cat <<'EOF' > /usr/local/bin/neuroui
#!/usr/bin/env bash
set -euo pipefail

if [ -x "${HOME}/.local/bin/neuroUI-setup" ]; then
  exec "${HOME}/.local/bin/neuroUI-setup" "$@"
fi

echo "neuroUI CLI: no local neuroUI-setup binary found at ~/.local/bin/neuroUI-setup"
echo "Usage: neuroui [status|intel|nvidia|setup]"
EOF
chmod 0755 /usr/local/bin/neuroui

FISH_FUNC_DIR="/etc/fish/functions"
if [ -d /etc/fish ] || command -v fish >/dev/null 2>&1; then
  mkdir -p "$FISH_FUNC_DIR"
  cat <<'EOF' > "$FISH_FUNC_DIR/neuroui.fish"
function neuroui
    /usr/local/bin/neuroui $argv
end
EOF
fi

cat <<'EOF' > /etc/profile.d/neuroui.sh
neuroui() {
    /usr/local/bin/neuroui "$@"
}
EOF
chmod 0644 /etc/profile.d/neuroui.sh

# --- fastfetch hint ---
REAL_USER="${SUDO_USER:-${USER:-root}}"
USER_HOME="$(getent passwd "$REAL_USER" | cut -d: -f6 || true)"
FASTFETCH_CONFIG="${USER_HOME}/.config/fastfetch/config.jsonc"

if [ -n "$USER_HOME" ] && [ -f "$FASTFETCH_CONFIG" ]; then
  echo ""
  echo ":: fastfetch config detected for $REAL_USER!"
  echo "    Add this to your config.jsonc to use the neuroUI icon:"
  echo '    "logo": { "source": "/usr/share/pixmaps/neuroui.png", "type": "kitty" }'
fi

rm -f "$ICON_SRC"

echo ""
echo ":: neuroUI branding applied for $FAMILY! (◕‿◕✿)"
echo ":: Backups saved in $BACKUP_DIR"
echo ":: Reboot or re-login to see changes."
