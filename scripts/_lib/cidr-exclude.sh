#!/usr/bin/env bash
# Emits a comma-separated AllowedIPs value for WireGuard client configs.
# Covers the full IPv4 address space minus:
#   10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16   (RFC1918)
#   100.64.0.0/10                                (CGNAT, RFC6598)
#   169.254.0.0/16                               (link-local)
#   127.0.0.0/8                                  (loopback)
#   224.0.0.0/4, 240.0.0.0/4                     (multicast + reserved)
#
# Computed once via a CIDR-subtraction tool and recorded here.
# Source of truth: regenerate by piping the exclusion list through `wg-cidr-exclude`
# (or any equivalent) and replacing the constant.

emit_allowed_ipv4_minus_lan() {
  cat <<'EOF'
0.0.0.0/5, 8.0.0.0/7, 11.0.0.0/8, 12.0.0.0/6, 16.0.0.0/4, 32.0.0.0/3, 64.0.0.0/3, 96.0.0.0/6, 100.0.0.0/10, 100.128.0.0/9, 101.0.0.0/8, 102.0.0.0/7, 104.0.0.0/5, 112.0.0.0/4, 128.0.0.0/3, 160.0.0.0/5, 168.0.0.0/8, 169.0.0.0/9, 169.128.0.0/10, 169.192.0.0/11, 169.224.0.0/12, 169.240.0.0/13, 169.248.0.0/14, 169.252.0.0/15, 169.255.0.0/16, 170.0.0.0/7, 172.0.0.0/12, 172.32.0.0/11, 172.64.0.0/10, 172.128.0.0/9, 173.0.0.0/8, 174.0.0.0/7, 176.0.0.0/4, 192.0.0.0/9, 192.128.0.0/11, 192.160.0.0/13, 192.169.0.0/16, 192.170.0.0/15, 192.172.0.0/14, 192.176.0.0/12, 192.192.0.0/10, 193.0.0.0/8, 194.0.0.0/7, 196.0.0.0/6, 200.0.0.0/5, 208.0.0.0/4
EOF
}

# Same list, with an additional /32 (the WG endpoint) subtracted. Required for
# macOS clients: when AllowedIPs is granular (not 0.0.0.0/0), the WireGuard app
# does not auto-install an endpoint exception route, so the endpoint itself
# routes into the tunnel — and the handshake fails with ENETUNREACH before the
# tunnel can come up. Excluding the endpoint /32 keeps it reachable via the
# physical interface.
emit_allowed_ipv4_for_endpoint() {
  local endpoint_ip="${1:?usage: emit_allowed_ipv4_for_endpoint <ip>}"
  python3 - "${endpoint_ip}" "$(emit_allowed_ipv4_minus_lan)" <<'PY'
import sys, ipaddress
endpoint = ipaddress.ip_network(sys.argv[1] + "/32")
result = []
for cidr_str in sys.argv[2].split(", "):
    cidr = ipaddress.ip_network(cidr_str)
    if endpoint.subnet_of(cidr):
        result.extend(str(c) for c in cidr.address_exclude(endpoint))
    else:
        result.append(str(cidr))
result.sort(key=lambda s: (
    ipaddress.ip_network(s).network_address,
    ipaddress.ip_network(s).prefixlen,
))
print(", ".join(result))
PY
}

# Self-test: when invoked directly, print the list (optionally with endpoint excluded).
if [ "${BASH_SOURCE[0]}" = "${0}" ]; then
  if [ "$#" -ge 1 ]; then
    emit_allowed_ipv4_for_endpoint "$1"
  else
    emit_allowed_ipv4_minus_lan
  fi
fi
