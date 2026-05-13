output "public_ip" {
  description = "Reserved public IPv4 attached to the instance. Whitelist this with external services."
  value       = scaleway_instance_ip.this.address
}

output "instance_id" {
  description = "Scaleway instance ID."
  value       = scaleway_instance_server.this.id
}

output "ssh_user" {
  description = "User Ansible should connect as on the first run."
  value       = "root"
}

output "ssh_host" {
  description = "Hostname (IP) Ansible should target."
  value       = scaleway_instance_ip.this.address
}

output "security_group_id" {
  description = "Security group ID, for visibility."
  value       = scaleway_instance_security_group.this.id
}
