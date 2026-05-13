#!/usr/bin/env bash
# Add a WireGuard peer. Usage: scripts/add-peer.sh <peer-name>
#
# Workflow:
#   1. Generate a fresh keypair locally (workstation).
#   2. Pick the next free /32 in wg_subnet by parsing group_vars/vpn.yml.
#   3. Append the peer to group_vars/vpn.yml.
#   4. Add the public key to the ansible-vault file.
#   5. Render a client .conf at clients/<name>.conf.
#   6. Render a QR PNG at clients/<name>.png.
#   7. Print the cleanup checklist.
#
# After running this script, run `make ansible-run` to reconcile the server.

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=_lib/cidr-exclude.sh disable=SC1091
. "${REPO_ROOT}/scripts/_lib/cidr-exclude.sh"

PEER_NAME="${1:?usage: $0 <peer-name>}"

if [[ ! "${PEER_NAME}" =~ ^[a-z0-9-]+$ ]]; then
  echo "ERROR: peer name must match [a-z0-9-]+ (got: ${PEER_NAME})" >&2
  exit 1
fi

PEER_VAR_SAFE="${PEER_NAME//-/_}"
VPN_VARS="${REPO_ROOT}/ansible/group_vars/vpn.yml"
VAULT_FILE="${REPO_ROOT}/ansible/group_vars/vault.yml"
VAULT_PASS="${REPO_ROOT}/secrets/.vault_pass"
KEYS_DIR="${REPO_ROOT}/secrets/wg-keys"
CLIENT_DIR="${REPO_ROOT}/clients"
SERVER_PUB="${KEYS_DIR}/server.pub"

mkdir -p "${KEYS_DIR}" "${CLIENT_DIR}"

if grep -qE "^[[:space:]]*-[[:space:]]+name:[[:space:]]+${PEER_NAME}\$" "${VPN_VARS}" 2>/dev/null; then
  echo "ERROR: peer ${PEER_NAME} already exists in ${VPN_VARS}" >&2
  exit 1
fi

ENDPOINT_IP="$(terraform -chdir="${REPO_ROOT}/terraform" output -raw public_ip 2>/dev/null || true)"
if [ -z "${ENDPOINT_IP}" ]; then
  echo "ERROR: cannot read terraform output public_ip — has 'terraform apply' been run?" >&2
  exit 1
fi

if [ ! -f "${SERVER_PUB}" ]; then
  echo "ERROR: server public key not found at ${SERVER_PUB}" >&2
  echo "       The bootstrap script (scripts/bootstrap.sh) generates this." >&2
  exit 1
fi
SERVER_PUBKEY="$(cat "${SERVER_PUB}")"

WG_SUBNET="$(grep -E '^wg_subnet:' "${REPO_ROOT}/ansible/group_vars/all.yml" | awk -F'"' '{print $2}')"
WG_PORT="$(grep -E '^wireguard_port:' "${REPO_ROOT}/ansible/group_vars/all.yml" | awk '{print $2}')"

# Derive the /24 prefix from WG_SUBNET (e.g. "10.10.0.0/24" -> "10.10.0").
# The script only supports a /24 — peer count <= ~250 is the practical ceiling.
SUBNET_PREFIX="$(echo "${WG_SUBNET}" | awk -F. '{print $1"."$2"."$3}')"
PREFIX_REGEX="${SUBNET_PREFIX//./\\.}"

USED_OCTETS=$(grep -oE "allowed_ips:[[:space:]]+\"${PREFIX_REGEX}\.[0-9]+/32\"" "${VPN_VARS}" 2>/dev/null \
  | grep -oE "${PREFIX_REGEX}\.[0-9]+" \
  | awk -F. '{print $4}' \
  | sort -un)
NEXT=2
while echo "${USED_OCTETS}" | grep -qx "${NEXT}"; do
  NEXT=$((NEXT + 1))
done
if [ "${NEXT}" -ge 255 ]; then
  echo "ERROR: ${WG_SUBNET} is exhausted" >&2
  exit 1
fi
PEER_TUNNEL_IP="${SUBNET_PREFIX}.${NEXT}"

umask 077
PRIVKEY="$(wg genkey)"
PUBKEY="$(echo "${PRIVKEY}" | wg pubkey)"
echo "${PRIVKEY}" > "${KEYS_DIR}/${PEER_NAME}.key"
echo "${PUBKEY}"  > "${KEYS_DIR}/${PEER_NAME}.pub"
chmod 600 "${KEYS_DIR}/${PEER_NAME}.key"

ENCRYPTED=$(ansible-vault encrypt_string \
  --vault-password-file "${VAULT_PASS}" \
  --name "vault_wg_peer_${PEER_VAR_SAFE}_pub" \
  "${PUBKEY}")

printf '\n%s\n' "${ENCRYPTED}" >> "${VAULT_FILE}"

{
  echo ""
  echo "  - name: ${PEER_NAME}"
  echo "    public_key: \"{{ vault_wg_peer_${PEER_VAR_SAFE}_pub }}\""
  echo "    allowed_ips: \"${PEER_TUNNEL_IP}/32\""
} >> "${VPN_VARS}"

# If wg_peers was an empty list `[]`, replace it with a block list once.
sed -i.bak -E 's/^wg_peers: *\[\]$/wg_peers:/' "${VPN_VARS}" && rm -f "${VPN_VARS}.bak"

# Prepend the WG subnet so the client can reach the tunnel-side DNS resolver
# (10.10.0.1) and any other in-tunnel services. Without it, WireGuard's
# cryptokey routing drops outbound packets to 10.10.0.0/24.
ALLOWED_IPS="${WG_SUBNET}, $(emit_allowed_ipv4_for_endpoint "${ENDPOINT_IP}")"
CLIENT_CONF="${CLIENT_DIR}/${PEER_NAME}.conf"
cat >"${CLIENT_CONF}" <<EOF
[Interface]
PrivateKey = ${PRIVKEY}
Address    = ${PEER_TUNNEL_IP}/32
DNS        = ${SUBNET_PREFIX}.1

[Peer]
PublicKey           = ${SERVER_PUBKEY}
Endpoint            = ${ENDPOINT_IP}:${WG_PORT}
AllowedIPs          = ${ALLOWED_IPS}
PersistentKeepalive = 25
EOF
chmod 600 "${CLIENT_CONF}"

QR_PATH="${CLIENT_DIR}/${PEER_NAME}.png"
qrencode -t PNG -o "${QR_PATH}" -r "${CLIENT_CONF}"
chmod 600 "${QR_PATH}"

cat <<EOF

[OK] Peer ${PEER_NAME} added at ${PEER_TUNNEL_IP}
[OK] Vault updated (${VAULT_FILE})
[OK] vpn.yml updated (${VPN_VARS})
[OK] Client config: ${CLIENT_CONF}
[OK] QR code:       ${QR_PATH}

Next steps:
  1. Run the playbook to reconcile the server:
       cd ${REPO_ROOT} && make ansible-run
  2. Import the .conf or scan the QR code on ${PEER_NAME}.
  3. After import, DELETE local copies:
       rm ${CLIENT_CONF} ${QR_PATH} ${KEYS_DIR}/${PEER_NAME}.key
EOF
