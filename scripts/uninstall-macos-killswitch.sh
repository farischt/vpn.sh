#!/usr/bin/env bash
# Fully reverse install-macos-killswitch.sh. Idempotent — safe to run even if
# the kill switch isn't currently installed.
#
# Steps:
#   1. Unload the launchd job (if loaded).
#   2. Delete the plist file.
#   3. Strip the two-line anchor block from /etc/pf.conf.
#   4. Delete the anchor file.
#   5. Reload pf with the cleaned /etc/pf.conf so the rules drop immediately.

set -euo pipefail

if [ "$(uname -s)" != "Darwin" ]; then
  echo "ERROR: uninstall-macos-killswitch.sh runs on macOS only" >&2
  exit 1
fi

if [ "${EUID}" -ne 0 ]; then
  exec sudo "$0" "$@"
fi

PLIST_PATH=/Library/LaunchDaemons/com.farischtatou.vpn-killswitch.plist
ANCHOR_PATH=/etc/pf.anchors/com.farischtatou.vpn
PF_CONF=/etc/pf.conf
BACKUP="${PF_CONF}.before-vpn-killswitch-uninstall.$(date +%Y%m%d%H%M%S)"

# 1. Unload launchd job (ignore "not loaded" errors).
if [ -f "${PLIST_PATH}" ]; then
  launchctl unload "${PLIST_PATH}" 2>/dev/null || true
fi

# 2. Delete plist.
if [ -f "${PLIST_PATH}" ]; then
  rm -f "${PLIST_PATH}"
  echo "Removed ${PLIST_PATH}"
fi

# 3. Strip anchor lines from /etc/pf.conf. Backup first.
if grep -q "com.farischtatou.vpn" "${PF_CONF}"; then
  cp "${PF_CONF}" "${BACKUP}"
  # Remove the comment line + anchor line + load anchor line + the preceding
  # blank line that the installer added. Use python for robust multi-line edit.
  python3 - "${PF_CONF}" <<'PY'
import re, sys
p = sys.argv[1]
text = open(p).read()
# Remove the appended block. Match optional leading newline, comment line,
# anchor line, and load-anchor line.
pattern = re.compile(
    r'\n*# Loaded by com\.farischtatou\.vpn-killswitch\n'
    r'anchor "com\.farischtatou\.vpn"\n'
    r'load anchor "com\.farischtatou\.vpn" from "/etc/pf\.anchors/com\.farischtatou\.vpn"\n',
    re.MULTILINE,
)
new = pattern.sub('\n', text)
open(p, 'w').write(new)
PY
  echo "Stripped anchor lines from ${PF_CONF} (backup: ${BACKUP})"
fi

# 4. Delete the anchor file itself.
if [ -f "${ANCHOR_PATH}" ]; then
  rm -f "${ANCHOR_PATH}"
  echo "Removed ${ANCHOR_PATH}"
fi

# 5. Reload pf with the cleaned config so the rules drop immediately.
pfctl -f "${PF_CONF}" 2>/dev/null || true

echo "macOS kill switch fully uninstalled."
