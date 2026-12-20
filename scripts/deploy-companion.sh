#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TV_HOST="${TV_HOST:-${1:-}}"
TV_PORT="${TV_PORT:-5555}"

if [ -z "${TV_HOST}" ]; then
  echo "Usage: TV_HOST=<android-tv-ip> $0" >&2
  echo "   or: $0 <android-tv-ip>" >&2
  exit 1
fi

TV_ADB="${TV_HOST}:${TV_PORT}"
APK_PATH="${REPO_ROOT}/android-companion/app/build/outputs/apk/debug/app-debug.apk"

cleanup() {
  adb disconnect "${TV_ADB}" >/dev/null 2>&1 || true
}
trap cleanup EXIT

echo "=== 1. Running unit tests and building debug APK ==="
(
  cd "${REPO_ROOT}/android-companion"
  ./gradlew testDebugUnitTest assembleDebug --no-daemon
)

echo "=== 2. Installing onto Android TV (${TV_ADB}) ==="
adb connect "${TV_ADB}"
adb -s "${TV_ADB}" install -r "${APK_PATH}"

echo "=== 3. Granting NotificationListenerService & WRITE_SECURE_SETTINGS ==="
adb -s "${TV_ADB}" shell cmd notification allow_listener \
  dev.moooyo.tx5companion/dev.moooyo.tx5companion.media.CompanionNotificationListener
adb -s "${TV_ADB}" shell pm grant dev.moooyo.tx5companion android.permission.WRITE_SECURE_SETTINGS || true

echo "=== 4. Safely appending Tx5AccessibilityService (preserving existing services) ==="
CURRENT_A11Y="$(adb -s "${TV_ADB}" shell settings get secure enabled_accessibility_services | tr -d '\r\n')"
OUR_SVC="dev.moooyo.tx5companion/dev.moooyo.tx5companion.accessibility.Tx5AccessibilityService"
if [ -z "${CURRENT_A11Y}" ] || [ "${CURRENT_A11Y}" = "null" ]; then
  NEW_A11Y="${OUR_SVC}"
elif echo "${CURRENT_A11Y}" | grep -qF "${OUR_SVC}"; then
  NEW_A11Y="${CURRENT_A11Y}"
else
  NEW_A11Y="${CURRENT_A11Y}:${OUR_SVC}"
fi
adb -s "${TV_ADB}" shell settings put secure enabled_accessibility_services "${NEW_A11Y}"
adb -s "${TV_ADB}" shell settings put secure accessibility_enabled 1
echo "enabled_accessibility_services=${NEW_A11Y}"

echo "=== 5. Verifying Companion HTTP /api/health ==="
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do
  if curl -sf --max-time 2 "http://${TV_HOST}:8766/api/health"; then
    echo ""
    echo "=== Tx5Companion is healthy on http://${TV_HOST}:8766 ==="
    exit 0
  fi
  sleep 1
done

echo "ERROR: Companion health endpoint did not respond within 15s" >&2
exit 1
