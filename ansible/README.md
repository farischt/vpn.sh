# Ansible for this project — a tour for newcomers

This directory is the **Ansible** layer of the project. Ansible configures the operating system on the Scaleway VPS that Terraform provisions. If you're new to Ansible, read this top-to-bottom once; afterwards it should be a reference.

---

## The single most important thing to understand

**Ansible runs on your Mac and reaches out to the Scaleway VPS over SSH.** It does **not** install anything on your Mac, change your Mac's settings, or touch any local config. The Mac is just the *control node*; the *managed host* is the Scaleway box in Paris.

```
┌─────────────────┐    SSH (key auth)     ┌──────────────────────┐
│  Your Mac       │  ──────────────────▶  │  Scaleway VPS (PAR1) │
│  (control node) │                       │  (managed host)      │
│                 │   • runs apt          │                      │
│  ansible-       │   • writes files      │  debian_bookworm     │
│  playbook       │   • starts services   │                      │
└─────────────────┘   • applies rules     └──────────────────────┘
```

Everything Ansible does in this project — install WireGuard, set up `nftables`, configure `unbound`, harden `sshd` — happens **on the VPS**. Your Mac is never modified by Ansible.

---

## What Ansible actually is (90-second version)

- **Declarative.** You describe the desired state of the system in YAML; Ansible figures out what needs to change to get there.
- **Agentless.** No daemon on the managed host. Ansible SSHs in and runs Python modules ad-hoc.
- **Idempotent.** Running the same playbook twice produces the same result. The second run reports `changed=0` — nothing to do.

The unit of work is a **task**. A task uses a **module** (e.g. `ansible.builtin.apt` to install packages, `ansible.builtin.template` to render a Jinja2 template to a file). Tasks are grouped into **roles**. Roles are sequenced by a **playbook**.

---

## How the pieces fit together in this project

```
ansible.cfg                      ← Ansible's own config (where to find inventory, ssh args, etc.)
requirements.yml                 ← Ansible Collections needed (install once with ansible-galaxy)
site.yml                         ← The playbook. Names which roles run, in which order.
inventory/
  hosts.yml                      ← The list of managed hosts. Generated from Terraform output.
group_vars/
  all.yml                        ← Variables visible to every host.
  vpn.yml                        ← Variables visible to hosts in the `vpn` group.
  vault.yml                      ← Same scope, but ansible-vault encrypted (secrets).
roles/
  common/                        ← Role 1: bring the box from raw Debian to hardened baseline.
  wireguard/                     ← Role 2: install + configure WireGuard server.
  unbound/                       ← Role 3: install + configure recursive DNS resolver.
```

When you run `ansible-playbook site.yml`, Ansible:

1. Reads `inventory/hosts.yml` to find the host(s) to target.
2. Connects over SSH (using the key declared in the inventory).
3. Gathers facts from the host (OS family, default network interface, etc.).
4. Runs each role in `site.yml`'s order: `common` → `wireguard` → `unbound`.
5. Inside each role, runs `tasks/main.yml` from top to bottom.
6. If any task reports `changed`, queued handlers (e.g. "restart sshd") fire at the end of the play.

---

## The playbook (`site.yml`) explained line by line

```yaml
---
- name: Configure Scaleway VPN host       # Human-readable name for this play
  hosts: vpn                              # Target hosts in the `vpn` inventory group
  become: true                            # Use `sudo` on the managed host (all tasks)
  gather_facts: true                      # Collect facts (OS, interfaces, etc.) first
  roles:                                  # Run these roles in order
    - role: common
    - role: wireguard
    - role: unbound
```

That's the whole playbook. Everything else lives inside the three roles.

---

## Role anatomy

Every Ansible role has the same directory layout. We use only the parts we need:

```
roles/<name>/
  defaults/main.yml      ← Default values for role variables (lowest priority).
  tasks/main.yml         ← The list of tasks (the actual work).
  handlers/main.yml      ← Handlers — special tasks that only run when notified by a `notify:`.
  templates/             ← Jinja2 templates that get rendered to files on the host.
  files/                 ← Static files that get copied verbatim to the host.
```

### Handlers — the one non-obvious concept

A **handler** is a task that runs only when another task tells it to (via `notify:`), and only **once per play** no matter how many tasks notified it.

Example from `roles/common/tasks/main.yml`:

```yaml
- name: Render hardened sshd_config
  ansible.builtin.template:
    src: sshd_config.j2
    dest: /etc/ssh/sshd_config
    validate: "/usr/sbin/sshd -t -f %s"
  notify: Restart sshd        # ← if this task changes the file, queue the `Restart sshd` handler
```

The handler in `roles/common/handlers/main.yml`:

```yaml
- name: Restart sshd
  ansible.builtin.service:
    name: ssh
    state: restarted
```

If you re-run the playbook and `sshd_config` is already up to date, the template task reports `ok` (not `changed`), the handler is not notified, and sshd does **not** get restarted. This is what idempotency looks like in practice.

---

## The three roles in this project

### `common` — hardened baseline

- Creates an `admin` user with passwordless sudo, installs your SSH key for it.
- Locks down `sshd_config`: no root login, no password auth, key-only, no agent forwarding.
- Installs `nftables` with a default-deny ingress policy plus NAT for the WireGuard subnet.
- Enables `unattended-upgrades` for automatic security patches.
- Sets timezone to `Europe/Paris`.

After `common` runs once, you should never SSH in as `root` again — only as `admin`.

### `wireguard` — the VPN itself

- Installs `wireguard` + `wireguard-tools` via apt.
- Enables IPv4 forwarding via `/etc/sysctl.d/99-wireguard.conf` (and explicitly disables IPv6 forwarding so there are no leaks).
- Renders `/etc/wireguard/wg0.conf` from a template, filling in:
  - the server private key (from `vault.yml`)
  - each peer's public key + tunnel IP (from `group_vars/vpn.yml`)
- Starts and enables `wg-quick@wg0`.
- On config changes, uses `wg syncconf` to reload **without dropping existing tunnels** — important when you add a 4th peer while peers 1–3 are connected.

### `unbound` — recursive DNS for the tunnel

- Installs `unbound`.
- Binds it only to the WireGuard interface IP (`10.10.0.1`), so it's unreachable from the public internet.
- Configures it as a recursive resolver (asks the root servers, not a third-party resolver).
- Installs a systemd timer that refreshes the DNS root hints weekly.

This is what makes the geolocation goal work: when an external service does a reverse DNS or geo-IP lookup on your resolver, it sees the Scaleway VPS in France — not Cloudflare's anycast network.

---

## Variables — where they live, precedence

When a template renders `{{ wireguard_port }}`, Ansible looks up the variable in this order (later wins):

1. Role `defaults/main.yml`            ← lowest priority (you can override anywhere)
2. `group_vars/all.yml`                ← applies to all hosts
3. `group_vars/<group>.yml`            ← applies to hosts in a group (e.g. `vpn.yml`)
4. `host_vars/<host>.yml`              ← per-host (we don't use this)
5. Vars set inside the playbook or task
6. Command-line `-e var=value`         ← highest priority

In practice, this project keeps things simple:
- Shared config (port numbers, subnets) → `group_vars/all.yml`
- Per-peer entries → `group_vars/vpn.yml`
- Secrets → `group_vars/vault.yml` (encrypted)

---

## Vault — encrypted secrets

`ansible-vault` is Ansible's built-in encryption. We use it for two things:

1. **Server WireGuard private key.** Set once by `scripts/bootstrap.sh` during the very first run.
2. **Per-peer public keys.** Appended by `scripts/add-peer.sh` each time you onboard a device.

The vault is unlocked using the password in `secrets/.vault_pass`. That file is gitignored and is your single root-of-trust — **back it up to your password manager**.

Manual vault operations (rare; the scripts do it for you):

```bash
# View the encrypted file decrypted
ansible-vault view --vault-password-file secrets/.vault_pass ansible/group_vars/vault.yml

# Edit it interactively
ansible-vault edit --vault-password-file secrets/.vault_pass ansible/group_vars/vault.yml

# Encrypt a single value to append
ansible-vault encrypt_string --vault-password-file secrets/.vault_pass \
  --name my_secret_var 'the secret value'
```

---

## Inventory — telling Ansible which host to manage

`inventory/hosts.yml` is **generated**, not hand-written. The generator is `scripts/tf-output-to-inventory.sh` (it reads `terraform output -json`). Its output looks like:

```yaml
all:
  children:
    vpn:                              # ← this is the group name `site.yml` targets
      hosts:
        vpn-par1:
          ansible_host: 51.x.x.x      # ← the reserved IP from Terraform
          ansible_user: admin         # ← root for the very first run, admin afterwards
          ansible_ssh_private_key_file: /Users/you/.ssh/id_ed25519_vpn
          ansible_python_interpreter: /usr/bin/python3
```

You don't edit this file. `scripts/bootstrap.sh` regenerates it twice during the first bootstrap (once with `ansible_user: root` for the initial connection, once with `admin` after the `common` role has created that user).

---

## Running things

| What | Command |
|---|---|
| Install Ansible Collections this project needs | `ansible-galaxy collection install -r ansible/requirements.yml` |
| Full playbook (all roles, all hosts in `vpn` group) | `make ansible-run` (= `ansible-playbook site.yml` from `ansible/`) |
| Just check the syntax without connecting | `make ansible-syntax` |
| Lint the playbook + roles | `make lint` (runs `ansible-lint`) |
| Format Ansible YAML | The project uses `yamllint` via `.yamllint`; format manually as needed |
| Dry-run (show what would change without changing it) | `cd ansible && ansible-playbook --check --diff site.yml` |
| Run only one role | `cd ansible && ansible-playbook site.yml --tags <role-name>` (we don't currently tag — add `tags:` to the role inclusion in `site.yml` if you want this) |

---

## Idempotency — what to expect on a re-run

A converged system should give you something like:

```
PLAY RECAP ****************************************************
vpn-par1 : ok=24  changed=0  unreachable=0  failed=0
```

If `changed` is non-zero on a second consecutive run, something is wrong — either there's drift on the host (someone hand-edited a file) or a task is not idempotent (a bug in this project). Investigate.

---

## Adding a peer (cross-reference)

You don't edit `group_vars/vpn.yml` by hand. Instead:

```bash
./scripts/add-peer.sh faris-ipad
make ansible-run
```

What `add-peer.sh` does:
1. Generates a fresh WireGuard keypair on your Mac.
2. Appends the new peer to `group_vars/vpn.yml` (with a `{{ vault_wg_peer_faris_ipad_pub }}` reference).
3. Appends the encrypted public key to `group_vars/vault.yml`.
4. Writes `clients/faris-ipad.conf` and `clients/faris-ipad.png` (the QR code).

Then `make ansible-run` renders the new `wg0.conf` on the server and hot-reloads it via `wg syncconf` — without dropping the tunnels of peers already connected.

After you import the config on the device, delete the local copy:

```bash
rm clients/faris-ipad.conf clients/faris-ipad.png secrets/wg-keys/faris-ipad.key
```

---

## Common questions

**Q: Can I run the playbook in "preview" mode to see what would change?**
Yes: `cd ansible && ansible-playbook --check --diff site.yml`. It runs every task in dry-run and shows file diffs for templates.

**Q: How do I add a new role?**
Create `roles/<name>/{defaults,tasks,handlers,templates}/main.yml` (only the parts you need), then add `- role: <name>` to `site.yml`'s `roles:` list. Use `roles/unbound/` as a small template — it has one task file, one handler, one template, and a couple of static files.

**Q: Is it safe to interrupt a playbook run (Ctrl-C)?**
Mostly yes — Ansible tasks are atomic-ish (the `template` module writes to a temp file and then renames). The worst case is a half-applied multi-task sequence; re-running converges it. Never interrupt during a critical service restart (sshd in particular) — wait the extra few seconds.

**Q: What if I lock myself out of SSH by misconfiguring `sshd_config`?**
Two safety nets exist:
1. The `template` task uses `validate: "/usr/sbin/sshd -t -f %s"`. If the rendered file is malformed, Ansible refuses to install it.
2. If you somehow do lock yourself out: Scaleway's web console has a serial console — boot into rescue mode from there.

**Q: Does running Ansible cost money?**
No. Ansible is free; it just runs SSH commands. The only money is the €7/mo Scaleway VPS that the playbook configures.

---

## Further reading (when curious)

- Official docs: <https://docs.ansible.com/ansible/latest/>
- The 12 most useful modules for a hardening playbook like ours:
  `ansible.builtin.apt`, `ansible.builtin.user`, `ansible.builtin.group`,
  `ansible.builtin.copy`, `ansible.builtin.template`, `ansible.builtin.service`,
  `ansible.builtin.systemd`, `ansible.builtin.lineinfile`, `ansible.builtin.file`,
  `ansible.builtin.command`, `ansible.posix.authorized_key`, `community.general.timezone`.
- Style: most of the project follows the "production" profile from `ansible-lint`. Run `make lint` before changes.
