output "public_ip" {
  description = "Reserved public IPv4. Whitelist this externally."
  value       = module.vpn_host.public_ip
}

output "ssh_host" {
  description = "SSH host (IP)."
  value       = module.vpn_host.ssh_host
}

output "ssh_user" {
  description = "SSH user for the FIRST run (root). After Ansible's common role runs, switch to 'admin'."
  value       = module.vpn_host.ssh_user
}

output "instance_id" {
  description = "Scaleway instance ID."
  value       = module.vpn_host.instance_id
}
