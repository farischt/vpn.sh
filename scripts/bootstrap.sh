#!/usr/bin/env bash
# End-to-end first-time setup. Idempotent — safe to re-run.
#
# Steps:
#   1. Pre-flight: env vars, vault password, ssh key.
#   2. Terraform: init + apply.
#   3. Wait for SSH on the new instance.
#   4. Generate the WireGuard server keypair if absent; insert into vault.
#   5. Probe: is admin@host already reachable with the operator key?
#       a. No  → first-time path: inventory(root) → play → inventory(admin) → play (convergence)
#       b. Yes → re-run path:     inventory(admin) → play (convergence)
#      Root SSH is disabled by the common role, so (a) only works on a fresh box.

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SECRETS_DIR="${REPO_ROOT}/secrets"
VAULT_PASS="${SECRETS_DIR}/.vault_pass"
SSH_KEY_PRIV="${HOME}/.ssh/id_ed25519_vpn"
SSH_KEY_PUB="${SSH_KEY_PRIV}.pub"
KEYS_DIR="${SECRETS_DIR}/wg-keys"

# --- 1. Pre-flight ----------------------------------------------------------
echo "==> Pre-flight checks"

for v in SCW_ACCESS_KEY SCW_SECRET_KEY SCW_DEFAULT_PROJECT_ID; do
  if [ -z "${!v:-}" ]; then
    echo "ERROR: ${v} is not set. Source secrets/scaleway.env first." >&2
    exit 1
  fi
done

[ -f "${VAULT_PASS}" ] || { echo "ERROR: ${VAULT_PASS} missing." >&2; exit 1; }
[ -f "${SSH_KEY_PUB}" ] || { echo "ERROR: ${SSH_KEY_PUB} missing." >&2; exit 1; }
[ -f "${REPO_ROOT}/terraform/terraform.tfvars" ] || { echo "ERROR: terraform.tfvars missing." >&2; exit 1; }

mkdir -p "${KEYS_DIR}"

# --- 2. Terraform -----------------------------------------------------------
echo "==> Terraform apply"
terraform -chdir="${REPO_ROOT}/terraform" init -input=false
terraform -chdir="${REPO_ROOT}/terraform" apply -auto-approve

PUBLIC_IP="$(terraform -chdir="${REPO_ROOT}/terraform" output -raw public_ip)"
echo "    Public IP: ${PUBLIC_IP}"

# --- 3. Wait for SSH --------------------------------------------------------
echo "==> Waiting for SSH on ${PUBLIC_IP}:22"
for i in $(seq 1 30); do
  if nc -z -w 3 "${PUBLIC_IP}" 22 >/dev/null 2>&1; then
    echo "    SSH is up after ${i} attempts"
    break
  fi
  sleep 3
done
nc -z -w 3 "${PUBLIC_IP}" 22 >/dev/null 2>&1 || { echo "ERROR: SSH never came up." >&2; exit 1; }

# --- 4. Server keypair ------------------------------------------------------
if [ ! -f "${KEYS_DIR}/server.key" ]; then
  echo "==> Generating server WireGuard keypair"
  umask 077
  wg genkey | tee "${KEYS_DIR}/server.key" | wg pubkey > "${KEYS_DIR}/server.pub"

  echo "==> Inserting server private key into vault"
  PRIV="$(cat "${KEYS_DIR}/server.key")"
  ENCRYPTED=$(ansible-vault encrypt_string \
    --vault-password-file "${VAULT_PASS}" \
    --name vault_wg_server_private_key \
    "${PRIV}")

  VAULT_FILE="${REPO_ROOT}/ansible/group_vars/vault.yml"
  if grep -q '^vault_wg_server_private_key:' "${VAULT_FILE}"; then
    echo "    Vault already has server key entry — skipping insert (verify manually if needed)"
  else
    printf '\n%s\n' "${ENCRYPTED}" >> "${VAULT_FILE}"
  fi
else
  echo "==> Reusing existing server keypair at ${KEYS_DIR}/server.{key,pub}"
fi

# --- 5. Probe whether admin SSH is already set up ---------------------------
# Once the common role has run, root SSH is disabled and admin is authorised.
# A successful admin probe means we're re-running on a bootstrapped box; skip
# the root pass entirely (it would just fail trying to log in as root).
echo "==> Probing admin@${PUBLIC_IP}"
if ssh -i "${SSH_KEY_PRIV}" \
       -o BatchMode=yes \
       -o ConnectTimeout=5 \
       -o StrictHostKeyChecking=accept-new \
       "admin@${PUBLIC_IP}" true 2>/dev/null; then
  ADMIN_READY=1
  echo "    admin reachable — skipping root pass"
else
  ADMIN_READY=0
  echo "    admin not reachable — first-time bootstrap path"
fi

# --- 6. Inventory + playbook run #1 -----------------------------------------
if [ "${ADMIN_READY}" -eq 0 ]; then
  echo "==> Generating inventory (user=root for first connection)"
  ANSIBLE_USER=root SSH_KEY="${SSH_KEY_PRIV}" "${REPO_ROOT}/scripts/tf-output-to-inventory.sh"

  echo "==> Running site.yml (first run, as root — creates admin user)"
  (cd "${REPO_ROOT}/ansible" && ansible-playbook site.yml)
fi

# --- 7. Inventory(admin) + convergence run ----------------------------------
echo "==> Generating inventory (user=admin)"
ANSIBLE_USER=admin SSH_KEY="${SSH_KEY_PRIV}" "${REPO_ROOT}/scripts/tf-output-to-inventory.sh"

echo "==> Running site.yml as admin (changed=0 expected if already converged)"
(cd "${REPO_ROOT}/ansible" && ansible-playbook site.yml)

cat <<EOF

==========================================================================
VPN host bootstrapped.

  Reserved IP:  ${PUBLIC_IP}
  SSH:          admin@${PUBLIC_IP}  (key: ${SSH_KEY_PRIV})

Next:
  1. Add peers:    ${REPO_ROOT}/scripts/add-peer.sh faris-macbook
                   ${REPO_ROOT}/scripts/add-peer.sh faris-iphone
                   ${REPO_ROOT}/scripts/add-peer.sh faris-ipad
  2. macOS kill switch (optional):
                   sudo ${REPO_ROOT}/scripts/install-macos-killswitch.sh
  3. Verify (see README.md):
                   curl -4 ifconfig.io     # must equal ${PUBLIC_IP}
                   curl ipinfo.io          # must show FR
==========================================================================
EOF
