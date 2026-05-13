provider "scaleway" {
  # Credentials come from environment variables:
  #   SCW_ACCESS_KEY
  #   SCW_SECRET_KEY
  #   SCW_DEFAULT_PROJECT_ID
  #   SCW_DEFAULT_REGION
  #   SCW_DEFAULT_ZONE
}

module "vpn_host" {
  source         = "./modules/scaleway-vpn-host"
  project_id     = var.project_id
  ssh_public_key = file(var.ssh_public_key_path)
  name           = var.name
  instance_type  = var.instance_type
}
