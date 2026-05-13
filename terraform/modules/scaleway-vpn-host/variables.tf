variable "name" {
  description = "Name tag applied to all resources in this module."
  type        = string
  default     = "vpn-par1"
}

variable "project_id" {
  description = "Scaleway project ID. Resources are created in this project."
  type        = string
}

variable "region" {
  description = "Scaleway region."
  type        = string
  default     = "fr-par"
}

variable "zone" {
  description = "Scaleway zone within the region."
  type        = string
  default     = "fr-par-1"
}

variable "instance_type" {
  description = "Scaleway instance type. DEV1-S is the recommended baseline."
  type        = string
  default     = "DEV1-S"
}

variable "image" {
  description = "Scaleway instance image label."
  type        = string
  default     = "debian_bookworm"
}

variable "ssh_public_key" {
  description = "Operator's SSH public key (contents, not a path). Registered as a Scaleway IAM SSH key."
  type        = string
}

variable "ssh_key_name" {
  description = "Display name for the Scaleway IAM SSH key resource."
  type        = string
  default     = "vpn-admin"
}

variable "wireguard_port" {
  description = "UDP port WireGuard listens on. Opened in the security group."
  type        = number
  default     = 51820
}

variable "ssh_port" {
  description = "TCP port for SSH on the instance. Opened in the security group."
  type        = number
  default     = 22
}

variable "tags" {
  description = "Tags applied to the instance."
  type        = list(string)
  default     = ["vpn", "wireguard", "managed-by-terraform"]
}
