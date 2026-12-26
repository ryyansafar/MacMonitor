#!/bin/bash
# ─────────────────────────────────────────────────────────────────────────────
#  MacMonitor — One-line Installer
#  Usage: curl -fsSL https://raw.githubusercontent.com/ryyansafar/MacMonitor/main/install.sh | bash
# ─────────────────────────────────────────────────────────────────────────────

set -euo pipefail

REPO="ryyansafar/MacMonitor"   # ← change this before pushing
APP_NAME="Macmonitor"
INSTALL_DIR="/Applications"
LATEST_URL="https://github.com/$REPO/releases/latest"

# ── Colours ──────────────────────────────────────────────────────────────────
R='\033[0;31m' G='\033[0;32m' Y='\033[1;33m' B='\033[0;34m'
W='\033[1;37m' D='\033[2m' NC='\033[0m' BOLD='\033[1m'

header() {
    echo ""
    echo -e "${BOLD}${B}  MacMonitor Installer${NC}"
    echo -e "${D}  ────────────────────────────────────────────${NC}"
    echo ""
}

step()  { echo -e "  ${B}→${NC}  $1"; }
ok()    { echo -e "  ${G}✓${NC}  $1"; }
warn()  { echo -e "  ${Y}!${NC}  $1"; }
fail()  { echo -e "  ${R}✗${NC}  $1"; echo ""; exit 1; }

header

# ── 1. Check Apple Silicon ────────────────────────────────────────────────────
step "Checking system..."
if [[ "$(uname -m)" != "arm64" ]]; then
    fail "MacMonitor requires Apple Silicon (M1 / M2 / M3 / M4). Intel Macs are not supported."
fi

OS_VER=$(sw_vers -productVersion)
OS_MAJOR=$(echo "$OS_VER" | cut -d. -f1)
if (( OS_MAJOR < 13 )); then
    fail "macOS 13 Ventura or later is required. You have $OS_VER."
fi
ok "Apple Silicon · macOS $OS_VER"

# ── 2. Download MacMonitor ────────────────────────────────────────────────────
step "Downloading MacMonitor..."
TMP_DIR=$(mktemp -d)
DMG_PATH="$TMP_DIR/MacMonitor.dmg"

# Release assets are versioned (MacMonitor-X.Y.Z.dmg), so read the latest tag
# from where the "latest" page redirects to.
VERSION=$(curl -fsSL -o /dev/null -w '%{url_effective}' "$LATEST_URL" | sed 's#.*/tag/v##')
DMG_URL="https://github.com/$REPO/releases/download/v$VERSION/MacMonitor-$VERSION.dmg"

if ! curl -fSL --progress-bar "$DMG_URL" -o "$DMG_PATH"; then
    fail "Download failed. Check your internet connection or visit: https://github.com/$REPO/releases"
fi
ok "Downloaded"

# ── 3. Install the app ────────────────────────────────────────────────────────
step "Installing $APP_NAME.app to $INSTALL_DIR..."

# Mount DMG
MOUNT_POINT=$(hdiutil attach "$DMG_PATH" -nobrowse -noautoopen | awk -F'\t' '/\/Volumes\//{print $NF}')

# Remove old version if present
if [ -d "$INSTALL_DIR/$APP_NAME.app" ]; then
    warn "Removing previous version..."
    rm -rf "$INSTALL_DIR/$APP_NAME.app"
fi

# Copy app
cp -R "$MOUNT_POINT/$APP_NAME.app" "$INSTALL_DIR/"

# Unmount
hdiutil detach "$MOUNT_POINT" -quiet

# Remove quarantine flag (allows running without Gatekeeper prompt)
xattr -rd com.apple.quarantine "$INSTALL_DIR/$APP_NAME.app" 2>/dev/null || true

# Cleanup
rm -rf "$TMP_DIR"
ok "Installed to $INSTALL_DIR/$APP_NAME.app"

# ── Sensor helper ─────────────────────────────────────────────────────────────
#    Always replaced so it matches the app. Root-owned; the folder is recreated
#    because /Users/Shared is writable by every user.
step "Installing the sensor helper (you may be asked for your password)..."
HELPER_DIR="/Users/Shared/MacMonitor"
sudo rm -rf "$HELPER_DIR"
sudo mkdir -p "$HELPER_DIR"
sudo cp "$INSTALL_DIR/$APP_NAME.app/Contents/MacOS/macmonitor-helper" "$HELPER_DIR/"
sudo chown -R root:wheel "$HELPER_DIR"
sudo chmod 755 "$HELPER_DIR" "$HELPER_DIR/macmonitor-helper"
# Versions before 2.1.0 gave mactop passwordless root. It is no longer used.
sudo rm -f /etc/sudoers.d/macmonitor
ok "Helper installed"

# ── 4. Launch ────────────────────────────────────────────────────────────────
step "Launching MacMonitor..."
open "$INSTALL_DIR/$APP_NAME.app"

# ── Done ─────────────────────────────────────────────────────────────────────
echo ""
echo -e "  ${G}${BOLD}All done!${NC}"
echo ""
echo -e "  MacMonitor is now running in your menu bar."
echo -e "  ${D}Look for the 🟢 indicator at the top right of your screen.${NC}"
echo ""
echo -e "  ${D}To add the desktop widget:${NC}"
echo -e "  ${D}Right-click your desktop → Edit Widgets → MacMonitor${NC}"
echo ""
echo -e "  ${D}To launch automatically on login:${NC}"
echo -e "  ${D}System Settings → General → Login Items → add MacMonitor${NC}"
echo ""
