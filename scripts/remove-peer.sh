#!/usr/bin/env bash
# Remove a WireGuard peer. Usage: scripts/remove-peer.sh <peer-name>
#
# Removes the entry from group_vars/vpn.yml and the encrypted variable from
# vault.yml. Run `make ansible-run` afterwards to reconcile the server (the
# wg syncconf handler drops the peer immediately).

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PEER_NAME="${1:?usage: $0 <peer-name>}"
PEER_VAR_SAFE="${PEER_NAME//-/_}"
VPN_VARS="${REPO_ROOT}/ansible/group_vars/vpn.yml"
VAULT_FILE="${REPO_ROOT}/ansible/group_vars/vault.yml"

if ! grep -qE "^[[:space:]]*-[[:space:]]+name:[[:space:]]+${PEER_NAME}\$" "${VPN_VARS}"; then
  echo "ERROR: peer ${PEER_NAME} not found in ${VPN_VARS}" >&2
  exit 1
fi

python3 - "${VPN_VARS}" "${PEER_NAME}" <<'PY'
import re, sys
path, name = sys.argv[1], sys.argv[2]
text = open(path).read()
pattern = re.compile(
    rf"\n  - name: {re.escape(name)}\n    public_key: .*\n    allowed_ips: .*\n",
    re.MULTILINE,
)
new = pattern.sub("\n", text, count=1)
open(path, "w").write(new)
PY

python3 - "${VAULT_FILE}" "${PEER_VAR_SAFE}" <<'PY'
import re, sys
path, var = sys.argv[1], sys.argv[2]
text = open(path).read()
pattern = re.compile(
    rf"^vault_wg_peer_{re.escape(var)}_pub:\s*!vault \|\n(?:\s{{2,}}.+\n)+",
    re.MULTILINE,
)
new = pattern.sub("", text, count=1)
open(path, "w").write(new)
PY

echo "Removed ${PEER_NAME}. Run 'make ansible-run' to reconcile the server."
