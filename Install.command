#!/bin/bash
# MacMonitor — post-install setup
# Run this once after dragging MacMonitor.app to /Applications

APP="/Applications/Macmonitor.app"
HELPER_DIR="/Users/Shared/MacMonitor"
HELPER_SRC="$APP/Contents/MacOS/macmonitor-helper"
LEGACY_SUDOERS="/etc/sudoers.d/macmonitor"

echo ""
echo "MacMonitor Setup"
echo "────────────────"

# ── 1. Verify app is installed ────────────────────────────────────────────────
if [ ! -d "$APP" ]; then
  echo ""
  echo "Macmonitor.app not found in /Applications."
  echo "Please drag it to your Applications folder first, then run this script again."
  echo ""
  read -n 1 -s -r -p "Press any key to close..."
  exit 1
fi

# ── 2. Remove quarantine flag ─────────────────────────────────────────────────
echo ""
echo "→ Removing macOS quarantine flag..."
xattr -dr com.apple.quarantine "$APP" 2>/dev/null || true
echo "  Done."

# ── 3. Install the sensor helper ──────────────────────────────────────────────
#    Always replaced, so upgrades get the helper that matches the app. The folder
#    is recreated because /Users/Shared is writable by every user.
echo ""
echo "→ Installing the sensor helper (GPU, temperature, and power data)."
echo "  You may be prompted for your macOS password."
sudo rm -rf "$HELPER_DIR" &&
  sudo mkdir -p "$HELPER_DIR" &&
  sudo cp "$HELPER_SRC" "$HELPER_DIR/macmonitor-helper" &&
  sudo chown -R root:wheel "$HELPER_DIR" &&
  sudo chmod 755 "$HELPER_DIR" "$HELPER_DIR/macmonitor-helper" ||
  { echo "  Helper install failed."; read -n 1 -s -r -p "Press any key to close..."; exit 1; }
echo "  Done."

# ── 4. Remove the old mactop sudo rule ────────────────────────────────────────
#    Versions before 2.1.0 gave mactop passwordless root. It is no longer used.
if [ -f "$LEGACY_SUDOERS" ]; then
  echo ""
  echo "→ Removing the old mactop permission (no longer needed)..."
  sudo rm -f "$LEGACY_SUDOERS"
fi

# ── 5. Launch app ─────────────────────────────────────────────────────────────
echo ""
echo "✓ Setup complete. Launching MacMonitor..."
echo ""
open "$APP"
