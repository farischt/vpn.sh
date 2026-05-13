#!/usr/bin/env bash
# Render the pf anchor and launchd plist with the current VPN endpoint + port,
# install both, and load them via pfctl/launchctl. Idempotent.
#
# Reversal: scripts/uninstall-macos-killswitch.sh

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

if [ "$(uname -s)" != "Darwin" ]; then
  echo "ERROR: install-macos-killswitch.sh runs on macOS only" >&2
  exit 1
fi

# Read VPN endpoint + port BEFORE re-execing as root. `sudo` does not inherit
# the user's PATH, so terraform (typically in /opt/homebrew/bin) is not
# reachable as root. Pass the resolved values through via preserved env vars.
if [ -z "${VPN_ENDPOINT:-}" ]; then
  VPN_ENDPOINT="$(terraform -chdir="${REPO_ROOT}/terraform" output -raw public_ip)"
fi
if [ -z "${VPN_PORT:-}" ]; then
  VPN_PORT="$(grep -E '^wireguard_port:' "${REPO_ROOT}/ansible/group_vars/all.yml" | awk '{print $2}')"
fi

if [ "${EUID}" -ne 0 ]; then
  exec sudo --preserve-env=REPO_ROOT,VPN_ENDPOINT,VPN_PORT "$0" "$@"
fi

ENDPOINT_IP="${VPN_ENDPOINT}"
WG_PORT="${VPN_PORT}"

PHYS=$(networksetup -listallhardwareports \
       | awk '/Device:/ {print $2}' \
       | grep -E '^en[0-9]+$' \
       | tr '\n' ' ' | sed 's/[[:space:]]*$//')

ANCHOR_DIR=/etc/pf.anchors
ANCHOR_PATH=${ANCHOR_DIR}/com.farischtatou.vpn
PLIST_PATH=/Library/LaunchDaemons/com.farischtatou.vpn-killswitch.plist

mkdir -p "${ANCHOR_DIR}"

# PHYS is intentionally unquoted in the sed expression below so the
# space-separated interface list expands into the pf rule verbatim.
# shellcheck disable=SC2086
sed \
  -e "s|__VPN_ENDPOINT__|${ENDPOINT_IP}|g" \
  -e "s|__VPN_PORT__|${WG_PORT}|g" \
  -e "s|__PHYS_IFACES__|${PHYS}|g" \
  "${REPO_ROOT}/clients/macos/pf.vpn.conf.template" >"${ANCHOR_PATH}"

chown root:wheel "${ANCHOR_PATH}"
chmod 644 "${ANCHOR_PATH}"

if ! grep -q "anchor \"com.farischtatou.vpn\"" /etc/pf.conf; then
  cat <<'EOF' >>/etc/pf.conf

# Loaded by com.farischtatou.vpn-killswitch
anchor "com.farischtatou.vpn"
load anchor "com.farischtatou.vpn" from "/etc/pf.anchors/com.farischtatou.vpn"
EOF
fi

sed -e "s|__PF_ANCHOR_PATH__|${ANCHOR_PATH}|g" \
  "${REPO_ROOT}/clients/macos/com.farischtatou.vpn-killswitch.plist.template" >"${PLIST_PATH}"
chown root:wheel "${PLIST_PATH}"
chmod 644 "${PLIST_PATH}"

pfctl -E >/dev/null 2>&1 || true
pfctl -f /etc/pf.conf

launchctl unload "${PLIST_PATH}" 2>/dev/null || true
launchctl load -w "${PLIST_PATH}"

echo "macOS kill switch installed and loaded."
echo "  Anchor:        ${ANCHOR_PATH}"
echo "  Plist:         ${PLIST_PATH}"
echo "  pf.conf entry: anchor \"com.farischtatou.vpn\""
echo
echo "Temporarily disable: sudo launchctl unload \"${PLIST_PATH}\""
echo "Re-enable:           sudo launchctl load -w \"${PLIST_PATH}\""
echo "Fully uninstall:     sudo ${REPO_ROOT}/scripts/uninstall-macos-killswitch.sh"
