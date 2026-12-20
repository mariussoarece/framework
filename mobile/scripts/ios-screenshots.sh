#!/usr/bin/env bash
# App Store screenshots (iPhone 6.9", 1320 x 2868) from the iOS Simulator.
#
# Needs: a Mac with Xcode, and a simulator build of the app:
#   npx eas-cli build --profile screenshots --platform ios
#   (download the .tar.gz from expo.dev → Builds, or pass the URL printed at the end)
#
# Use:
#   ./scripts/ios-screenshots.sh <app.tar.gz | MyRitmio.app> [en|ro]
# Optional, to open them directly (ids from the demo studio, see the README note at the end):
#   CLASS_ID=<availability id> WORKOUT_ID=<workout id> SECTION_ID=<section id> ./scripts/ios-screenshots.sh ...
#
# For each screen the script opens it, then waits: fix anything by hand (scroll, close a pop-up), press Enter,
# and the picture is saved in screenshots/<lang>/.
set -euo pipefail

APP_INPUT="${1:?Give the simulator build: .tar.gz or .app}"
LANG_CODE="${2:-en}"
BUNDLE_ID="com.myritmio.app"
SCHEME="framework"
OUT="screenshots/$LANG_CODE"
mkdir -p "$OUT"

# 1. The app (.app folder), unpacked from the EAS .tar.gz if needed
APP_PATH="$APP_INPUT"
if [[ "$APP_INPUT" == *.tar.gz ]]; then
  TMP="$(mktemp -d)"
  tar -xzf "$APP_INPUT" -C "$TMP"
  APP_PATH="$(find "$TMP" -maxdepth 2 -name '*.app' -type d | head -1)"
fi
[[ -d "$APP_PATH" ]] || { echo "No .app found in $APP_INPUT"; exit 1; }

# 2. An iPhone Pro Max simulator (6.9" screen, the size App Store asks for)
UDID="$(xcrun simctl list devices available | grep -E 'iPhone 1[6-9] Pro Max' | tail -1 | grep -oE '[0-9A-F-]{36}')" || true
if [[ -z "${UDID:-}" ]]; then
  echo "No iPhone 16/17 Pro Max simulator. Add one in Xcode → Window → Devices and Simulators → Simulators → +."
  exit 1
fi
echo "Simulator: $(xcrun simctl list devices | grep "$UDID" | sed 's/^ *//')"
xcrun simctl boot "$UDID" 2>/dev/null || true
open -a Simulator --args -CurrentDeviceUDID "$UDID"
xcrun simctl bootstatus "$UDID" -b >/dev/null

# 3. A clean status bar: 9:41, full battery, full signal
xcrun simctl status_bar "$UDID" override --time "9:41" --batteryState charged --batteryLevel 100 \
  --cellularMode active --cellularBars 4 --wifiBars 3 --dataNetwork wifi

# 4. Install and start the app in the chosen language
xcrun simctl install "$UDID" "$APP_PATH"
LOCALE="en_US"; [[ "$LANG_CODE" == "ro" ]] && LOCALE="ro_RO"
launch() {
  xcrun simctl terminate "$UDID" "$BUNDLE_ID" 2>/dev/null || true
  xcrun simctl launch "$UDID" "$BUNDLE_ID" -AppleLanguages "($LANG_CODE)" -AppleLocale "$LOCALE" >/dev/null
}
launch

shot() {   # shot <file name> <route or empty> <what to check>
  local name="$1" route="$2" hint="$3"
  if [[ -n "$route" ]]; then
    xcrun simctl openurl "$UDID" "$SCHEME://$route" 2>/dev/null || true
    sleep 3
  fi
  read -r -p "→ $name: $hint. Press Enter to capture (s = skip) " answer
  [[ "$answer" == "s" ]] && return
  xcrun simctl io "$UDID" screenshot --type=png "$OUT/$name.png" >/dev/null
  echo "   saved $OUT/$name.png ($(sips -g pixelWidth -g pixelHeight "$OUT/$name.png" | awk '/pixel/ {printf "%s ", $2}'))"
}

echo
echo "Sign in as the DEMO CLIENT in the simulator (allow notifications), and if the app is not in"
echo "'$LANG_CODE', change the language in Settings. Then press Enter."
read -r

shot "01-home"       "home"                      "the studio's home page"
shot "02-book"       "schedule?tab=book"         "this week's classes"
if [[ -n "${CLASS_ID:-}" ]]; then
  shot "03-class"    "class/$CLASS_ID"           "a class with picture, price and Book class"
else
  shot "03-class"    ""                          "open a class with a picture (tap it in Book)"
fi
shot "04-workouts"   "workouts"                  "the sections with workouts"
if [[ -n "${WORKOUT_ID:-}" ]]; then
  shot "05-workout"  "workout/$WORKOUT_ID"       "a workout with its video"
else
  shot "05-workout"  ""                          "open a workout with a video"
fi
shot "06-memberships" "memberships"              "the memberships"
shot "07-week"       "schedule?tab=week"         "the week view"

echo
echo "Now sign in as the DEMO OWNER (Settings → Sign out, then sign in). Press Enter when you see the home page."
read -r
shot "08-owner-edit-home" "edit-home"            "editing the home page (theme, buttons)"
shot "09-owner-clients"   "clients"              "My clients"
shot "10-owner-schedule"  "schedule"             "the owner's schedule with requests"

xcrun simctl status_bar "$UDID" clear
echo
echo "Done: $(ls "$OUT" | wc -l | tr -d ' ') pictures in $OUT. Upload them in App Store Connect → the version → iPhone 6.9\" Display."
