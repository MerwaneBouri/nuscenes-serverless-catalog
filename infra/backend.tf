terraform {
  backend "s3" {
    bucket       = "nuscenes-tfstate-264524063905-eu-north-1"
    key          = "nuscenes-catalog/terraform.tfstate"
    region       = "eu-north-1"
    encrypt      = true
    use_lockfile = true
  }
}