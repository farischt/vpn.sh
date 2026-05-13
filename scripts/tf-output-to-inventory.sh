#!/usr/bin/env bash
# Generates ansible/inventory/hosts.yml from `terraform output -json`.
# After the first Ansible run (which creates the `admin` user and disables root),
# the inventory file is rewritten to use admin@<ip>.

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TF_DIR="${REPO_ROOT}/terraform"
INV_FILE="${REPO_ROOT}/ansible/inventory/hosts.yml"
SSH_KEY="${SSH_KEY:-${HOME}/.ssh/id_ed25519_vpn}"

if ! command -v terraform >/dev/null 2>&1; then
  echo "terraform not found in PATH" >&2
  exit 1
fi

if ! command -v jq >/dev/null 2>&1; then
  echo "jq not found in PATH (install with: brew install jq)" >&2
  exit 1
fi

mkdir -p "$(dirname "${INV_FILE}")"

json="$(terraform -chdir="${TF_DIR}" output -json)"
public_ip="$(echo "${json}" | jq -r '.public_ip.value')"
ssh_user="$(echo "${json}" | jq -r '.ssh_user.value')"

# Allow callers to override the SSH user (Ansible run #2 onward should use admin).
user="${ANSIBLE_USER:-${ssh_user}}"

cat >"${INV_FILE}" <<YAML
all:
  children:
    vpn:
      hosts:
        vpn-par1:
          ansible_host: ${public_ip}
          ansible_user: ${user}
          ansible_ssh_private_key_file: ${SSH_KEY}
          ansible_python_interpreter: /usr/bin/python3
YAML

echo "Wrote ${INV_FILE} (host=${public_ip}, user=${user}, key=${SSH_KEY})"
