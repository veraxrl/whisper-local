#!/bin/bash
# tools/install-macos.sh
# Team installer for macOS: installs Whisper Local from this checkout with the
# whisper.cpp (Metal GPU) engine, starts it at login, adds a Dock icon and
# launches it. Safe to re-run: after `git pull`, run it again to update.
#
#   git clone -b local/mic-entitlement https://github.com/veraxrl/whisper-local ~/whisper-local
#   bash ~/whisper-local/tools/install-macos.sh
#
# To update later: cd ~/whisper-local && git pull && bash tools/install-macos.sh

set -euo pipefail

REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"
SETTINGS="$HOME/.whisperkey/user_settings.yaml"
LAUNCH_AGENT="$HOME/Library/LaunchAgents/com.drajb.whisper-local.plist"
LOGIN_APP="$HOME/Library/Application Support/Whisper Local/Whisper Local.app"
DOCK_APP="$HOME/Applications/Whisper Local.app"

step() { printf '\n==> %s\n' "$1"; }
fail() { printf '\nError: %s\n' "$1" >&2; exit 1; }

# ── Prerequisites ────────────────────────────────────────────────────────────
# Apple's Command Line Tools build the login app that holds the mic and
# Accessibility permissions; Homebrew's Python 3.12 is the one with a working
# Tk for the app window (3.11-3.13 are supported, the system Python is too new).

[ "$(uname -s)" = "Darwin" ] || fail "this installer is for macOS."

step "Checking prerequisites"
if ! xcode-select -p >/dev/null 2>&1; then
    xcode-select --install || true
    fail "Apple's Command Line Tools are installing. Run this script again when that finishes."
fi
command -v brew >/dev/null || fail "Homebrew is required: https://brew.sh"
brew install python@3.12 python-tk@3.12
command -v uv >/dev/null || brew install uv
PYTHON="$(brew --prefix)/bin/python3.12"

# ── Install the app ──────────────────────────────────────────────────────────
# A regular (non-editable) install, so this checkout can move or be deleted
# afterwards. Same tool path every time, so the login app's permissions survive.

step "Installing Whisper Local from $REPO_DIR"
uv tool install --reinstall --python "$PYTHON" "$REPO_DIR[whispercpp]"
TOOL_PYTHON="$(uv tool dir)/whisper-local/bin/python"
WHISPER_LOCAL="$(uv tool dir --bin)/whisper-local"

# ── Team defaults (first install only) ──────────────────────────────────────
# whisper.cpp runs on the Mac GPU; the mic opens only while you dictate, so the
# orange mic indicator isn't on all day. Existing settings are left alone.

if [ ! -f "$SETTINGS" ]; then
    step "Applying team defaults"
    "$TOOL_PYTHON" - <<'EOF'
from whisper_key.config_manager import ConfigManager
settings = ConfigManager(quiet=True)
settings.update_user_setting('whisper', 'backend', 'whisper_cpp')
settings.update_user_setting('audio', 'release_mic_when_idle', True)
EOF
fi

# ── Start at login ───────────────────────────────────────────────────────────
# Only on first install: rebuilding the login app would make macOS ask for the
# microphone and Accessibility permissions again.

if [ ! -f "$LAUNCH_AGENT" ]; then
    step "Turning on start at login"
    "$WHISPER_LOCAL" --enable-autostart
fi
[ -d "$LOGIN_APP" ] || fail "the login app wasn't built; see ~/.whisperkey/app.log"

# ── Dock icon ────────────────────────────────────────────────────────────────
# A small app that starts Whisper Local if needed and opens its window, with
# the project's icon rendered at every macOS size.

step "Adding the Dock icon"
mkdir -p "$DOCK_APP/Contents/MacOS" "$DOCK_APP/Contents/Resources"
ICONSET="$(mktemp -d)/AppIcon.iconset"
"$TOOL_PYTHON" - "$ICONSET" <<'EOF'
import sys
from pathlib import Path
from whisper_key.ui.brand import render_mark
iconset = Path(sys.argv[1])
iconset.mkdir()
for points in (16, 32, 128, 256, 512):
    for scale in (1, 2):
        suffix = '@2x' if scale == 2 else ''
        render_mark(points * scale, margin=0.1).save(iconset / f'icon_{points}x{points}{suffix}.png')
EOF
iconutil -c icns "$ICONSET" -o "$DOCK_APP/Contents/Resources/AppIcon.icns"
rm -rf "$(dirname "$ICONSET")"

cat > "$DOCK_APP/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key><string>Whisper Local</string>
    <key>CFBundleIdentifier</key><string>local.whisper-local.dock</string>
    <key>CFBundleName</key><string>Whisper Local</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1</string>
    <key>CFBundleVersion</key><string>1</string>
</dict>
</plist>
EOF

cat > "$DOCK_APP/Contents/MacOS/Whisper Local" <<EOF
#!/bin/bash
# Starts Whisper Local through its login app (which holds the permissions) if
# it isn't running, then opens its window.
if ! pgrep -qf "whisper_key.main"; then
    open -g "$LOGIN_APP"
fi
"$WHISPER_LOCAL" --hub >/dev/null 2>&1 &
EOF
chmod +x "$DOCK_APP/Contents/MacOS/Whisper Local"
codesign --force --sign - "$DOCK_APP"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$DOCK_APP"

DOCK_ITEMS="$(defaults read com.apple.dock persistent-apps 2>/dev/null || true)"
if [[ "$DOCK_ITEMS" != *"Whisper%20Local.app"* ]]; then
    defaults write com.apple.dock persistent-apps -array-add \
        "<dict><key>tile-data</key><dict><key>file-data</key><dict><key>_CFURLString</key><string>file://${DOCK_APP// /%20}/</string><key>_CFURLStringType</key><integer>15</integer></dict></dict><key>tile-type</key><string>file-tile</string></dict>"
    killall Dock
fi

# ── (Re)start ────────────────────────────────────────────────────────────────

step "Starting Whisper Local"
pkill -f "whisper_key.main" 2>/dev/null || true
pkill -f "Whisper Local.app/Contents/MacOS/Whisper Local" 2>/dev/null || true
sleep 1
open "$LOGIN_APP"

cat <<'EOF'

Done. On first install, macOS asks for two permissions for "Whisper Local":
  1. Accessibility (System Settings > Privacy & Security > Accessibility): turn it on.
  2. Microphone: click Allow when it asks (on your first dictation).
The first launch downloads the speech model (~141 MB), then everything runs offline.

Hold Fn+Ctrl, wait for the start sound, speak, release. The text is pasted at the cursor.
EOF
