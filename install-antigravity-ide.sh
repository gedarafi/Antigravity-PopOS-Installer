#!/usr/bin/env bash
# install-antigravity-ide.sh
#
# Installs Antigravity IDE into /opt/antigravity-ide (system-wide, FHS standard),
# with a desktop launcher, icon, CLI symlink, and all desktop integrations:
#   - "Open With > Antigravity IDE" in the file manager (via .desktop MimeType)
#   - "Open in Antigravity IDE" right-click entry in Nautilus (GNOME only)
#   - antigravity-ide:// URL scheme handler  <-- fixes OAuth callback
#
# Usage:
#   ./install-antigravity-ide.sh "/path/to/extracted/Antigravity IDE"
#
# To uninstall:
#   sudo rm -rf /opt/antigravity-ide
#   sudo rm -f /usr/local/bin/antigravity-ide
#   rm -f ~/.local/share/applications/antigravity-ide.desktop
#   sudo rm -f /usr/share/icons/hicolor/512x512/apps/antigravity-ide.png
#   sudo gtk-update-icon-cache /usr/share/icons/hicolor
#   update-desktop-database ~/.local/share/applications/

set -euo pipefail

# ─── Helpers ────────────────────────────────────────────────────────────────

GREEN='\033[0;32m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
NC='\033[0m'

info()  { echo -e "${GREEN}[✔]${NC} $*"; }
warn()  { echo -e "${YELLOW}[!]${NC} $*"; }
error() { echo -e "${RED}[✘]${NC} $*" >&2; }

# ─── Validate input ─────────────────────────────────────────────────────────

SRC="${1:-}"
if [ -z "$SRC" ] || [ ! -x "$SRC/antigravity-ide" ]; then
    echo "Usage: $0 \"/path/to/extracted/Antigravity IDE\""
    echo "  (Expected to find an executable 'antigravity-ide' inside that directory.)"
    exit 1
fi
SRC="$(cd "$SRC" && pwd)"

# ─── Config ─────────────────────────────────────────────────────────────────

APP_NAME="antigravity-ide"
APP_DISPLAY="Antigravity IDE"
BINARY="antigravity-ide"

# /opt is the FHS-standard location for third-party software (needs sudo)
DEST="/opt/$APP_NAME"

# Icon goes in the system-wide hicolor theme
ICON_DEST="/usr/share/icons/hicolor/512x512/apps/$APP_NAME.png"

# .desktop file: per-user (no sudo needed)
DESKTOP="$HOME/.local/share/applications/$APP_NAME.desktop"

# CLI symlink: /usr/local/bin is the standard place for manually installed
# system-wide commands
BIN_LINK="/usr/local/bin/$APP_NAME"

# Nautilus extension: per-user Python extension for right-click menu
NAUTILUS_EXT_DIR="$HOME/.local/share/nautilus-python/extensions"
NAUTILUS_EXT_FILE="$NAUTILUS_EXT_DIR/$APP_NAME.py"

# ─── Sudo check ─────────────────────────────────────────────────────────────

if ! sudo -v 2>/dev/null; then
    error "This script needs sudo to install into /opt and /usr/local/bin."
    error "Run it as a user with sudo privileges."
    exit 1
fi

echo
echo "Installing $APP_DISPLAY to $DEST ..."
echo

# ─── 1. Copy app into /opt ──────────────────────────────────────────────────

info "Copying app files to $DEST (requires sudo)..."

sudo rm -rf "$DEST"
sudo cp -r "$SRC" "$DEST"
sudo chmod +x "$DEST/$BINARY"

# ─── 2. Install icon ────────────────────────────────────────────────────────

info "Installing icon..."

ORIG_ICON="$DEST/resources/app/resources/linux/code.png"

if [ ! -f "$ORIG_ICON" ]; then
    warn "Icon not found at $ORIG_ICON — launcher will have no icon."
else
    # Resize to 512x512 if ImageMagick is available, otherwise use as-is
    ICON_TMP="$(mktemp --suffix=.png)"
    if command -v magick >/dev/null 2>&1; then
        magick "$ORIG_ICON" -resize 512x512 "$ICON_TMP"
    elif command -v convert >/dev/null 2>&1; then
        convert "$ORIG_ICON" -resize 512x512 "$ICON_TMP"
    else
        warn "ImageMagick not found; installing icon at original size."
        cp "$ORIG_ICON" "$ICON_TMP"
    fi

    sudo install -Dm644 "$ICON_TMP" "$ICON_DEST"
    rm -f "$ICON_TMP"

    sudo gtk-update-icon-cache /usr/share/icons/hicolor 2>/dev/null || \
        warn "gtk-update-icon-cache failed (non-fatal, icon may not show immediately)"
fi

# ─── 3. AppArmor sandbox handling ───────────────────────────────────────────
# On Ubuntu 24.04+ and Pop OS, unprivileged user namespaces are restricted by
# AppArmor. Electron/Chromium apps need them for sandboxing. We try to install
# a proper AppArmor profile first; if that fails we fall back to --no-sandbox.

EXEC_LINE="\"$DEST/$BINARY\" %F"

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
        EXEC_LINE="\"$DEST/$BINARY\" --no-sandbox %F"
    fi
fi

# ─── 4. Create .desktop launcher ────────────────────────────────────────────
# MimeType includes:
#   - text/plain          → "Open With Antigravity IDE" for text files
#   - inode/directory     → "Open With Antigravity IDE" for folders
#   - x-scheme-handler/antigravity-ide  → handles antigravity-ide:// OAuth URLs

info "Creating desktop launcher..."

mkdir -p "$(dirname "$DESKTOP")"
cat > "$DESKTOP" <<EOF
[Desktop Entry]
Name=$APP_DISPLAY
Comment=Code editor
GenericName=Text Editor
Exec=$EXEC_LINE
Icon=$APP_NAME
Terminal=false
Type=Application
Categories=Development;IDE;TextEditor;
StartupWMClass=$APP_NAME
MimeType=text/plain;inode/directory;application/x-antigravity-ide-workspace;x-scheme-handler/antigravity-ide;
Actions=new-empty-window;

[Desktop Action new-empty-window]
Name=New Empty Window
Exec=$EXEC_LINE --new-window
Icon=$APP_NAME
EOF

chmod +x "$DESKTOP"

update-desktop-database "$HOME/.local/share/applications" 2>/dev/null || \
    warn "update-desktop-database failed (non-fatal)"

# ─── 5. Register antigravity-ide:// URL scheme ──────────────────────────────
# Routes OAuth callbacks from the browser back to the IDE.

info "Registering antigravity-ide:// URL scheme..."

xdg-mime default "$APP_NAME.desktop" x-scheme-handler/antigravity-ide

REGISTERED="$(xdg-settings get default-url-scheme-handler antigravity-ide 2>/dev/null || echo '')"
if [ "$REGISTERED" = "$APP_NAME.desktop" ]; then
    info "URL scheme registered successfully: antigravity-ide:// -> $APP_NAME.desktop"
else
    warn "URL scheme registration may not have worked (got: '$REGISTERED')."
    warn "Try logging out and back in, then re-running:"
    warn "  xdg-settings set default-url-scheme-handler antigravity-ide $APP_NAME.desktop"
fi

# ─── 6. CLI symlink ─────────────────────────────────────────────────────────

info "Creating CLI symlink at $BIN_LINK (requires sudo)..."

sudo ln -sf "$DEST/$BINARY" "$BIN_LINK"

# ─── 7. Nautilus "Open in Antigravity IDE" right-click entry ────────────────
# GNOME / Nautilus only. Requires python3-nautilus.
# Skipped silently if Nautilus is not the active file manager.

install_nautilus_extension() {
    if ! command -v nautilus >/dev/null 2>&1; then
        return 0  # not a Nautilus desktop, silently skip
    fi

    if ! dpkg -s python3-nautilus >/dev/null 2>&1; then
        echo
        warn "Nautilus 'Open in $APP_DISPLAY' menu entry needs python3-nautilus."
        if [ -t 0 ]; then
            read -r -p "  Install it now? (sudo apt install python3-nautilus) [Y/n] " ans
        else
            ans="Y"
        fi
        case "${ans:-Y}" in
            [Nn]*) warn "Skipping Nautilus extension."; return 0 ;;
        esac
        sudo apt-get install -y python3-nautilus || {
            warn "Failed to install python3-nautilus; skipping Nautilus extension."
            return 0
        }
    fi

    info "Installing Nautilus right-click extension..."

    mkdir -p "$NAUTILUS_EXT_DIR"
    cat > "$NAUTILUS_EXT_FILE" <<PYEOF
"""Nautilus right-click entry: Open in Antigravity IDE."""
import os
import subprocess
from urllib.parse import unquote, urlparse

import gi
for _v in ("4.1", "4.0", "3.0"):
    try:
        gi.require_version("Nautilus", _v)
        break
    except ValueError:
        continue
from gi.repository import GObject, Nautilus

APP_DISPLAY = "$APP_DISPLAY"
BINARY = "$DEST/$BINARY"


def _local_path(file_info):
    parts = urlparse(file_info.get_uri())
    if parts.scheme != "file":
        return None
    return unquote(parts.path)


def _launch(paths):
    subprocess.Popen([BINARY, *paths], start_new_session=True)


class OpenInAntigravityIDE(GObject.GObject, Nautilus.MenuProvider):
    def _item(self, name, label, paths):
        item = Nautilus.MenuItem(name=name, label=label, tip=f"Open in {APP_DISPLAY}")
        item.connect("activate", lambda _i, _p=paths: _launch(_p))
        return item

    def get_file_items(self, files):
        paths = [p for p in (_local_path(f) for f in files) if p]
        if not paths:
            return []
        return [self._item("AntigravityIDE::open_files",
                           f"Open in {APP_DISPLAY}", paths)]

    def get_background_items(self, folder):
        path = _local_path(folder)
        if not path:
            return []
        return [self._item("AntigravityIDE::open_folder",
                           f"Open Folder in {APP_DISPLAY}", [path])]
PYEOF

    nautilus -q 2>/dev/null || true
    info "Nautilus extension installed at $NAUTILUS_EXT_FILE"
    info "Nautilus restarted — open windows will reappear shortly."
}

install_nautilus_extension

# ─── Done ───────────────────────────────────────────────────────────────────

echo
echo -e "${GREEN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
info "$APP_DISPLAY installed successfully!"
echo
echo "  App files : $DEST"
echo "  CLI       : $BIN_LINK  (run: antigravity-ide)"
echo "  Launcher  : $DESKTOP"
echo "  Icon      : $ICON_DEST"
echo
echo "  Launch from your app menu, or run:  antigravity-ide"
echo "  OAuth login should now work in Brave / Chrome."
echo -e "${GREEN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
echo
warn "If the app menu doesn't show it yet, log out and back in."