# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this repo is

Self-hosted WireGuard VPN on a Scaleway DEV1-S in `fr-par-1` with a reserved Flexible IPv4. Goal is a static French egress IP for a small set of personal devices — used for IP-whitelist eligibility and consistent French geolocation (both HTTP source IP and DNS resolver IP).

## Layer boundaries (non-negotiable)

The repo is split into three layers with strict responsibilities. Do not blur them.

- **`terraform/`** owns infrastructure only: VPS, reserved IPv4, SSH key registration, security group. It knows nothing about WireGuard, peers, DNS, or the OS. Outputs `public_ip`, `ssh_host`, `ssh_user`, `instance_id`.
- **`ansible/`** owns everything inside the OS: user creation, sshd hardening, nftables, WireGuard install + `wg0.conf`, unbound. It reads the inventory generated from Terraform outputs. Must remain idempotent — the bootstrap deliberately runs the playbook twice and expects `changed=0` on the second pass.
- **`scripts/`** owns the glue: TF → inventory translation, server keypair generation, peer add/remove (which mutates `ansible/group_vars/vpn.yml` + `vault.yml`), and client-side macOS kill switch. Imperative, but each script is idempotent and safe to re-run.

If you find yourself wanting to teach Terraform about peers, or Ansible about Scaleway, stop — that's a layer violation. The bridge is `scripts/tf-output-to-inventory.sh`.

## Bootstrap flow (what `scripts/bootstrap.sh` actually does)

The script branches on whether the box has been bootstrapped before. Understand both paths before modifying any step:

1. Pre-flight: require `SCW_ACCESS_KEY/SCW_SECRET_KEY/SCW_DEFAULT_PROJECT_ID`, the vault password file, and the operator SSH key.
2. `terraform apply` — provisions VPS + reserved IP + SG (no-op on re-run).
3. Wait for SSH on the new instance.
4. On _first_ run only, generate the server WireGuard keypair locally with `wg genkey` and insert the private key into `ansible/group_vars/vault.yml` using `ansible-vault encrypt_string`. Re-runs reuse the existing keypair.
5. **Probe**: try `ssh admin@<ip> true` with the operator key.
6. **First-time path** (probe fails): render inventory with `ansible_user=root`, run `site.yml` as root — this creates the `admin` user, authorises the operator SSH key, hardens sshd, and disables root login.
7. **Both paths**: render inventory with `ansible_user=admin`, run `site.yml` as admin. On first-time bootstrap this is the convergence pass (`changed=0` expected). On re-run this is the only Ansible pass.

The root pass is load-bearing on a fresh box (it creates the admin user) but a footgun on a bootstrapped one (root SSH is disabled after first convergence). The probe in step 5 is what makes the script safely re-runnable.

Convergence rule: failure on the admin pass = role is not idempotent — fix the role, don't paper over it.

## Critical invariants

Things that are easy to break by accident — guard them:

- **Reserved IP is declared independently of the server** in `terraform/modules/scaleway-vpn-host/main.tf`. This is what survives `terraform destroy && terraform apply` and preserves every external whitelist entry. Do not couple the IP's lifecycle to the instance.
- **Peer reconciliation uses `wg syncconf`, not `wg-quick down/up`.** See the `Reload wireguard` handler in `ansible/roles/wireguard/handlers/main.yml`. Restarting the interface drops every existing tunnel; `syncconf` applies peer-list deltas hot. Don't change this.
- **Unbound binds only to `10.10.0.1` (the wg0 IP)**, and nftables drops UDP/53 on the public interface. Two independent controls against open-resolver abuse — keep both.
- **IPv6 is disabled inside the tunnel.** Client `AllowedIPs` is v4-only (`scripts/_lib/cidr-exclude.sh`). The macOS kill switch blocks v6 egress on physical interfaces so it can't leak via the real ISP. Don't enable v6 without revisiting the leak story end-to-end.
- **Vault password is the single root-of-trust.** `secrets/.vault_pass` decrypts everything else. It's gitignored; losing it means rotating every key. Never commit anything from `secrets/`.
- **`clients/*.conf` and `clients/*.png` contain peer private keys.** Gitignored. The add-peer flow prints a cleanup checklist — after a peer imports the config, the local copy gets deleted.

## Common commands

All commands run from the repo root.

```bash
make init                       # brew bundle (one-time workstation setup)
make lint                       # shellcheck on scripts/ + ansible-lint
make fmt                        # terraform fmt -recursive
make validate                   # terraform validate (no backend)
make plan                       # terraform plan → secrets/plan.out
make apply                      # terraform apply secrets/plan.out
make destroy                    # terraform destroy
make ansible-syntax             # ansible-playbook --syntax-check site.yml
make ansible-run                # ansible-playbook site.yml (reconcile server)
make bootstrap                  # full end-to-end first-time setup
make peer-add    NAME=<name>    # add a peer; then `make ansible-run`
make peer-remove NAME=<name>    # remove a peer; then `make ansible-run`
```

Run a single Ansible role for fast iteration:

```bash
cd ansible && ansible-playbook site.yml --tags wireguard       # if tags exist
cd ansible && ansible-playbook site.yml --start-at-task "Render /etc/wireguard/wg0.conf"
```

Sourcing Scaleway creds is required before any Terraform command:

```bash
source secrets/scaleway.env
```

## Peer management

Peers are declarative. The source of truth is `ansible/group_vars/vpn.yml` (non-secret entries) plus `ansible/group_vars/vault.yml` (ansible-vault encrypted public keys, keyed `vault_wg_peer_<name_with_underscores>_pub`). The scripts mutate both atomically:

- `scripts/add-peer.sh <name>` — generates a fresh keypair locally, picks the next free `/32` in `wg_subnet` (parsed from `vpn.yml`), appends the peer to `vpn.yml`, encrypts the public key into `vault.yml`, renders `clients/<name>.conf` and `clients/<name>.png`, prints the cleanup checklist. Peer name must match `[a-z0-9-]+`.
- `scripts/remove-peer.sh <name>` — inverse.
- After either script, run `make ansible-run` to reconcile the server.

The script is hard-coded to a `/24` (peer count ≤ ~250). If you need a different subnet size, generalise both the subnet parser and the cleanup checklist.

## Secrets model

```
secrets/                       (gitignored entirely)
├── .vault_pass                vault password — root of trust
├── scaleway.env               SCW_* API creds
├── terraform.tfstate(.backup) local Terraform state
└── wg-keys/                   server + ephemeral peer privates
    ├── server.key  server.pub
    └── <peer>.key  <peer>.pub  (deleted after peer imports the config)
```

Repository can safely be public — every secret is gitignored, and peer _public_ keys are vault-encrypted in `group_vars/vault.yml` (defence in depth, not strictly necessary).

## macOS kill switch (opt-in)

`scripts/install-macos-killswitch.sh` installs a `pf` anchor at `/etc/pf.anchors/com.farischtatou.vpn` and a launchd job at `/Library/LaunchDaemons/com.farischtatou.vpn-killswitch.plist`. The anchor blocks egress on physical interfaces when the WireGuard tunnel is down; LAN, DHCP, mDNS, and the VPN endpoint stay reachable. It's currently _not installed_ on this workstation — Faris runs the VPN with manual hygiene (see README "Manual VPN hygiene" checklist) and will enable the kill switch later.

The script re-execs with `sudo` and uses `--preserve-env` to pass through `VPN_ENDPOINT`/`VPN_PORT`, because `sudo` strips PATH and terraform is in `/opt/homebrew/bin`. Don't break this pattern.

Reversal is `scripts/uninstall-macos-killswitch.sh` — kept symmetric with the installer.

## Style and conventions

- YAML is linted by `.yamllint` (line-length warning at 120, truthy values `true/false/yes/no`, braces `max-spaces-inside: 1`).
- Bash scripts use `set -euo pipefail` and `shellcheck` clean.
- Ansible tasks use FQCN module names (`ansible.builtin.*`, `ansible.posix.*`, `community.general.*`).
- Variables that don't strictly need a role prefix carry `# noqa: var-naming[no-role-prefix]` to silence ansible-lint where the prefix would harm clarity.

## Git workflow note

Don't run `git commit` on the user's behalf in this repo — stage changes if useful, but stop there. The user commits themselves.
