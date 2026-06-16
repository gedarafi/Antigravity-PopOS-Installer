#!/usr/bin/env bash
# install-antigravity.sh
#
# Installs Google Antigravity 2.0 into /opt/antigravity (system-wide, FHS standard),
# with a desktop launcher, icon, CLI symlink, and OAuth URL scheme registration.
#
# Usage:
#   ./install-antigravity.sh /path/to/extracted/Antigravity-x64
#
# What this script does:
#   1. Copies the app to /opt/antigravity  (needs sudo)
#   2. Extracts and installs the app icon
#   3. Handles AppArmor sandbox restrictions (Ubuntu 24.04+ / Pop OS)
#   4. Creates a .desktop launcher
#   5. Registers the antigravity:// URL scheme  <-- fixes OAuth callback
#   6. Creates a CLI symlink in /usr/local/bin  (needs sudo)
#
# To uninstall:
#   sudo rm -rf /opt/antigravity
#   sudo rm -f /usr/local/bin/antigravity
#   rm -f ~/.local/share/applications/antigravity.desktop
#   rm -f ~/.local/share/icons/hicolor/512x512/apps/antigravity.png
#   update-desktop-database ~/.local/share/applications/

set -euo pipefail

# ─── Helpers ────────────────────────────────────────────────────────────────

GREEN='\033[0;32m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
NC='\033[0m' # No Color

info()    { echo -e "${GREEN}[✔]${NC} $*"; }
warn()    { echo -e "${YELLOW}[!]${NC} $*"; }
error()   { echo -e "${RED}[✘]${NC} $*" >&2; }

# ─── Validate input ─────────────────────────────────────────────────────────

SRC="${1:-}"
if [ -z "$SRC" ] || [ ! -x "$SRC/antigravity" ]; then
    echo "Usage: $0 /path/to/extracted/Antigravity-x64"
    echo "  (Expected to find an executable 'antigravity' inside that directory.)"
    exit 1
fi
SRC="$(cd "$SRC" && pwd)"

# ─── Config ─────────────────────────────────────────────────────────────────

APP_NAME="antigravity"
APP_DISPLAY="Antigravity"
BINARY="antigravity"

# /opt is the FHS-standard location for third-party software (needs sudo)
DEST="/opt/$APP_NAME"

# Icon goes in the system-wide hicolor theme
ICON_DEST="/usr/share/icons/hicolor/512x512/apps/$APP_NAME.png"

# .desktop file: per-user so no sudo needed for this part
DESKTOP="$HOME/.local/share/applications/$APP_NAME.desktop"

# CLI symlink: /usr/local/bin is the standard place for manually installed
# system-wide commands (as opposed to /usr/bin which is for the package manager)
BIN_LINK="/usr/local/bin/$APP_NAME"

# ─── Sudo check ─────────────────────────────────────────────────────────────

if ! sudo -v 2>/dev/null; then
    error "This script needs sudo to install into /opt and /usr/local/bin."
    error "Run it as a user with sudo privileges."
    exit 1
fi

echo
echo "Installing $APP_DISPLAY to $DEST ..."
echo

# ─── 1. Extract icon from app.asar ──────────────────────────────────────────

info "Extracting icon from app bundle..."

ICON_TMP="$(mktemp --suffix=.png)"
python3 - "$SRC/resources/app.asar" "$ICON_TMP" <<'PY'
import json, struct, sys
asar, out = sys.argv[1], sys.argv[2]
with open(asar, "rb") as f:
    f.read(4)
    struct.unpack("<I", f.read(4))
    struct.unpack("<I", f.read(4))
    hdr_len = struct.unpack("<I", f.read(4))[0]
    hdr = f.read(hdr_len)
    data_start = f.tell()
    j = json.loads(hdr.split(b"\x00", 1)[0].decode("utf-8", "ignore"))
info = j["files"]["icon.png"]
with open(asar, "rb") as f:
    f.seek(data_start + int(info["offset"]))
    open(out, "wb").write(f.read(int(info["size"])))
PY

# ─── 2. Copy app into /opt ──────────────────────────────────────────────────

info "Copying app files to $DEST (requires sudo)..."

sudo rm -rf "$DEST"
sudo cp -r "$SRC" "$DEST"
sudo chmod +x "$DEST/$BINARY"

# ─── 3. Install icon ────────────────────────────────────────────────────────

info "Installing icon..."

sudo install -Dm644 "$ICON_TMP" "$ICON_DEST"
rm -f "$ICON_TMP"

# Update icon cache so the launcher and .desktop file can find it
sudo gtk-update-icon-cache /usr/share/icons/hicolor 2>/dev/null || \
    warn "gtk-update-icon-cache failed (non-fatal, icon may not show immediately)"

# ─── 4. AppArmor sandbox handling ───────────────────────────────────────────
# On Ubuntu 24.04+ and Pop OS, unprivileged user namespaces are restricted by
# AppArmor. Electron/Chromium apps need them for sandboxing. We try to install
# a proper AppArmor profile first; if that fails we fall back to --no-sandbox.

EXEC_LINE="\"$DEST/$BINARY\" %U"

USERNS_RESTRICTED="$(cat /proc/sys/kernel/apparmor_restrict_unprivileged_userns 2>/dev/null || echo 0)"
if [ "$USERNS_RESTRICTED" = "1" ]; then
    warn "AppArmor restricts unprivileged user namespaces (common on Pop OS / Ubuntu 24.04+)."
    warn "Installing a one-time AppArmor profile so Chromium's sandbox works correctly..."

    PROFILE_NAME="${APP_NAME}"
    PROFILE_PATH="/etc/apparmor.d/${PROFILE_NAME}"
    PROFILE_BODY="abi <abi/4.0>,
include <tunables/global>

profile ${PROFILE_NAME} \"$DEST/$BINARY\" flags=(unconfined) {
  userns,
  include if exists <local/${PROFILE_NAME}>
}
"
    if echo "$PROFILE_BODY" | sudo tee "$PROFILE_PATH" >/dev/null \
       && sudo apparmor_parser -r "$PROFILE_PATH"; then
        info "AppArmor profile installed at $PROFILE_PATH"
    else
        warn "AppArmor profile install failed. Falling back to --no-sandbox."
        warn "The app will still work, but with a slightly reduced sandbox."
        EXEC_LINE="\"$DEST/$BINARY\" --no-sandbox %U"
    fi
fi

# ─── 5. Create .desktop launcher ────────────────────────────────────────────
# MimeType=x-scheme-handler/antigravity is what makes OAuth callbacks work.
# Without it, clicking "Open xdg-open" in the browser gives:
#   "No apps installed that can open antigravity://oauth-success"

info "Creating desktop launcher..."

mkdir -p "$(dirname "$DESKTOP")"
cat > "$DESKTOP" <<EOF
[Desktop Entry]
Name=$APP_DISPLAY
Comment=Antigravity agent control surface
Exec=$EXEC_LINE
Icon=$APP_NAME
Terminal=false
Type=Application
Categories=Development;IDE;
StartupWMClass=$APP_NAME
MimeType=x-scheme-handler/antigravity;x-scheme-handler/antigravity-ide;
EOF

# Make the .desktop file trusted
chmod +x "$DESKTOP"

# Rebuild the MIME/desktop database so the system sees the new entry
update-desktop-database "$HOME/.local/share/applications" 2>/dev/null || \
    warn "update-desktop-database failed (non-fatal)"

# ─── 6. Register antigravity:// URL scheme ──────────────────────────────────
# This is the key step that routes OAuth callbacks from the browser back to
# the app. Without this, the browser doesn't know which app handles the scheme.

info "Registering antigravity:// URL scheme..."

xdg-mime default "$APP_NAME.desktop" x-scheme-handler/antigravity
xdg-mime default "$APP_NAME.desktop" x-scheme-handler/antigravity-ide

# Double-check registration worked
REGISTERED="$(xdg-settings get default-url-scheme-handler antigravity 2>/dev/null || echo '')"
if [ "$REGISTERED" = "$APP_NAME.desktop" ]; then
    info "URL scheme registered successfully: antigravity:// -> $APP_NAME.desktop"
else
    warn "URL scheme registration may not have worked (got: '$REGISTERED')."
    warn "Try logging out and back in, then re-running:"
    warn "  xdg-settings set default-url-scheme-handler antigravity $APP_NAME.desktop"
fi

# ─── 7. CLI symlink ─────────────────────────────────────────────────────────
# /usr/local/bin is the standard place for system-wide manually installed
# commands. It takes priority over /usr/bin in PATH on most distros.

info "Creating CLI symlink at $BIN_LINK (requires sudo)..."

sudo ln -sf "$DEST/$BINARY" "$BIN_LINK"

# ─── Done ───────────────────────────────────────────────────────────────────

echo
echo -e "${GREEN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
info "$APP_DISPLAY installed successfully!"
echo
echo "  App files : $DEST"
echo "  CLI       : $BIN_LINK  (run: antigravity)"
echo "  Launcher  : $DESKTOP"
echo "  Icon      : $ICON_DEST"
echo
echo "  Launch from your app menu, or run:  antigravity"
echo "  OAuth login should now work in Brave / Chrome."
echo -e "${GREEN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
echo
warn "If the app menu doesn't show it yet, log out and back in."
