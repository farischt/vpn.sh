resource "scaleway_iam_ssh_key" "admin" {
  name       = var.ssh_key_name
  public_key = var.ssh_public_key
  project_id = var.project_id
}

resource "scaleway_instance_ip" "this" {
  type       = "routed_ipv4"
  project_id = var.project_id
  zone       = var.zone
  tags       = var.tags
}

resource "scaleway_instance_security_group" "this" {
  name                    = "${var.name}-sg"
  description             = "Allow SSH and WireGuard; deny all other ingress."
  project_id              = var.project_id
  zone                    = var.zone
  inbound_default_policy  = "drop"
  outbound_default_policy = "accept"
  tags                    = var.tags

  inbound_rule {
    action   = "accept"
    protocol = "TCP"
    port     = var.ssh_port
    ip_range = "0.0.0.0/0"
  }

  inbound_rule {
    action   = "accept"
    protocol = "UDP"
    port     = var.wireguard_port
    ip_range = "0.0.0.0/0"
  }
}

resource "scaleway_instance_server" "this" {
  name              = var.name
  type              = var.instance_type
  image             = var.image
  project_id        = var.project_id
  zone              = var.zone
  ip_id             = scaleway_instance_ip.this.id
  security_group_id = scaleway_instance_security_group.this.id
  tags              = var.tags

  depends_on = [scaleway_iam_ssh_key.admin]
}
