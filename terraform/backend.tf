terraform {
  backend "local" {
    path = "../secrets/terraform.tfstate"
  }
}
