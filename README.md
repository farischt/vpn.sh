# Scaleway WireGuard VPN

Self-hosted WireGuard VPN on a Scaleway DEV1-S in PAR1 with a reserved Flexible IPv4. Routes all v4 traffic (minus LAN) from a small set of personal devices through a static French IP — primarily for IP-whitelist eligibility and consistent French geolocation.

## Prerequisites

- macOS workstation (other Unixes work; macOS-specific bits clearly noted)
- Scaleway account with an API key (project-scoped is fine)
- Homebrew installed

## Quickstart

### 1. Install workstation dependencies

```bash
make init
```

Installs `terraform`, `ansible`, `scw`, `wireguard-tools`, `qrencode`, `shellcheck`, `ansible-lint` via the project `Brewfile`. Then install the Ansible collections:

```bash
ansible-galaxy collection install -r ansible/requirements.yml
```

### 2. Create local secrets

```bash
mkdir -p secrets/wg-keys

# Vault password (single root-of-trust — back this up to your password manager).
LC_ALL=C tr -dc 'A-Za-z0-9' </dev/urandom | head -c 64 > secrets/.vault_pass
chmod 600 secrets/.vault_pass

# Scaleway credentials.
cat > secrets/scaleway.env <<'EOF'
export SCW_ACCESS_KEY=...
export SCW_SECRET_KEY=...
export SCW_DEFAULT_PROJECT_ID=...
export SCW_DEFAULT_REGION=fr-par
export SCW_DEFAULT_ZONE=fr-par-1
EOF
chmod 600 secrets/scaleway.env

# SSH key dedicated to this VPN host.
ssh-keygen -t ed25519 -f ~/.ssh/id_ed25519_vpn -C vpn-admin -N ''
```

### 3. Configure Terraform

```bash
cp terraform/terraform.tfvars.example terraform/terraform.tfvars
# Edit terraform.tfvars: set project_id (UUID) and ssh_public_key_path (absolute path to your .pub).
```

### 4. Bootstrap

```bash
source secrets/scaleway.env
./scripts/bootstrap.sh
```

This provisions the VPS, generates the server WireGuard keypair on first run, runs the Ansible playbook twice (once as `root` to create the `admin` user, once as `admin` to verify idempotency), and prints the reserved IP. **This step costs money** — Scaleway billing starts the moment `terraform apply` succeeds.

### 5. Add peers

```bash
./scripts/add-peer.sh faris-macbook
./scripts/add-peer.sh faris-iphone
./scripts/add-peer.sh faris-ipad
make ansible-run                          # reconcile the server (wg syncconf)
```

For each peer:

- **macOS:** open the WireGuard app → _Import tunnel(s) from file_ → select `clients/faris-macbook.conf` → activate.
- **iOS / iPadOS:** open the WireGuard app → _+_ → _Create from QR code_ → scan `clients/<name>.png` → activate. Enable _On-Demand_ in tunnel settings for an iOS-managed kill switch.

After each device is set up, **delete the local copy** of the config + private key:

```bash
rm clients/faris-macbook.conf clients/faris-macbook.png secrets/wg-keys/faris-macbook.key
```

### 6. macOS kill switch (optional — defer until you're comfortable)

The kill switch is **opt-in**. It modifies `/etc/pf.conf` and installs a launchd job; while these changes are fully reversible (see below), it's reasonable to run the VPN without it for a while first and turn it on once you trust the setup.

Without the kill switch, **you** are responsible for verifying the tunnel is up before doing anything that depends on the static French IP. See the _Manual VPN hygiene_ checklist below.

When you're ready to enable it:

```bash
sudo ./scripts/install-macos-killswitch.sh
```

This installs a `pf` anchor + launchd job that blocks all egress on physical interfaces when the WireGuard tunnel is down. LAN, DHCP, mDNS, and the VPN endpoint remain reachable.

To remove it fully:

```bash
sudo ./scripts/uninstall-macos-killswitch.sh
```

To pause without uninstalling:

```bash
sudo launchctl unload /Library/LaunchDaemons/com.farischtatou.vpn-killswitch.plist
sudo pfctl -F all
```

To re-enable:

```bash
sudo launchctl load -w /Library/LaunchDaemons/com.farischtatou.vpn-killswitch.plist
```

---

## Manual VPN hygiene (when running without the kill switch)

Before doing anything that depends on the VPN's static IP — hitting an IP-whitelisted API, logging into a service that geo-locks by country, etc. — confirm the tunnel is actually up. Three quick checks, in increasing thoroughness:

```bash
# 1. Cheapest: just confirm IPv4 egress matches the reserved IP.
curl -4 -s ifconfig.io

# 2. Confirm country = France.
curl -s ipinfo.io | grep -E '"(ip|country|region|city)"'

# 3. Full audit (run when you suspect something is off):
curl -4 -s ifconfig.io          # must equal your reserved IP
curl -6 -s ifconfig.io           # must fail / time out (IPv6 is disabled in tunnel)
dig +short @10.10.0.1 example.com  # must resolve via the VPS resolver
```

If `curl -4 ifconfig.io` returns anything other than your reserved IP, **the VPN is not active** — open the WireGuard app and toggle the tunnel on before continuing.

On iOS / iPadOS, the equivalent of the kill switch is built in: enable _On-Demand_ in the WireGuard app's tunnel settings. iOS will refuse to send app traffic when the tunnel is down. No additional setup needed.

---

## Leak-verification checklist

Run on each device after bringing the tunnel up. Substitute `$VPN_IP` with the reserved IP printed by `bootstrap.sh`.

| #   | Check       | Command / URL                             | Pass criteria                                                                |
| --- | ----------- | ----------------------------------------- | ---------------------------------------------------------------------------- |
| 1   | Public IPv4 | `curl -4 ifconfig.io`                     | Returns `$VPN_IP`                                                            |
| 2   | Public IPv6 | `curl -6 ifconfig.io`                     | Fails / times out                                                            |
| 3   | DNS leak    | <https://dnsleaktest.com> (extended test) | All resolvers are `$VPN_IP` or its recursive upstreams; **no ISP resolvers** |
| 4   | WebRTC leak | <https://browserleaks.com/webrtc>         | Only the tunnel IP and `$VPN_IP` visible                                     |
| 5   | Geo lookup  | `curl ipinfo.io`                          | Country `FR`, region near Paris                                              |
| 6   | LAN access  | `ping <your router IP>`                   | Still works                                                                  |

All six should pass on macOS with the kill switch installed, and on iOS with on-demand enabled.

---

## Day-2 operations

| Need                                      | Command                                                                                     |
| ----------------------------------------- | ------------------------------------------------------------------------------------------- |
| Add a peer                                | `./scripts/add-peer.sh <name>` then `make ansible-run`                                      |
| Remove a peer                             | `./scripts/remove-peer.sh <name>` then `make ansible-run`                                   |
| Update OS packages on the VPS             | `make ansible-run` (unattended-upgrades handles security; this catches the rest)            |
| Reinstall the VPS (keep IP, keep clients) | `make destroy` then `./scripts/bootstrap.sh` — reserved IP and server keypair are preserved |
| Lint everything                           | `make lint`                                                                                 |
| Format Terraform                          | `make fmt`                                                                                  |
| Verify Terraform                          | `make validate`                                                                             |

---

## How it works (one-paragraph summary)

A Scaleway DEV1-S in `fr-par-1` runs WireGuard on UDP/51820 and a local `unbound` recursive resolver bound only to the WireGuard interface (`10.10.0.1`). Clients route `0.0.0.0/0` minus LAN through the tunnel and use `10.10.0.1` for DNS, so both HTTP source-IP and DNS resolver source-IP appear in France. `nftables` enforces default-deny ingress on the public interface and masquerades the WireGuard subnet outbound. IPv6 is disabled inside the tunnel; the macOS `pf` anchor blocks v6 egress on physical interfaces so it doesn't leak via the real ISP.

Peer management is declarative: peers live as entries in `ansible/group_vars/vpn.yml`, public keys are stored in an `ansible-vault`-encrypted `vault.yml`, and the `wg syncconf` reload handler applies peer-list deltas without dropping existing tunnels.

---

## Repository layout

See the [design doc, Section 3](docs/superpowers/specs/2026-05-12-scaleway-wireguard-design.md#3-repository-structure) for the full structure and boundary contracts.

---

## Cost

| Item                                      | Monthly       |
| ----------------------------------------- | ------------- |
| DEV1-S in PAR1                            | ~€7           |
| Reserved Flexible IPv4 (attached)         | included      |
| Reserved IP detached (reinstall window)   | ~€1           |
| Egress: first 100 GB free, then ~€0.01/GB | typically ~€0 |
| **Total**                                 | **~€7–8/mo**  |
