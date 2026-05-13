variable "project_id" {
  description = "Scaleway project ID. Resources are created in this project."
  type        = string
}

variable "ssh_public_key_path" {
  description = "Filesystem path to the operator's SSH public key (ed25519 recommended)."
  type        = string
}

variable "name" {
  description = "Name applied to the instance, IP, and security group."
  type        = string
  default     = "vpn-par1"
}

variable "instance_type" {
  description = "Scaleway instance type."
  type        = string
  default     = "DEV1-S"
}
