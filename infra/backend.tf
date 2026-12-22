# The bucket name is passed at init, so it stays out of the repo:
#   terraform -chdir=infra init -backend-config="bucket=<your-state-bucket>"
terraform {
  backend "s3" {
    key          = "secure-delivery/terraform.tfstate"
    region       = "ap-southeast-2"
    encrypt      = true
    use_lockfile = true
  }
}
