variable "region" {
  type    = string
  default = "ap-southeast-2"
}

variable "function_name" {
  type    = string
  default = "secure-delivery-demo"
}

variable "github_repository" {
  description = "OWNER/REPO that deploys this infrastructure"
  type        = string
}

variable "budget_email" {
  description = "Address for budget alerts; set in the gitignored terraform.tfvars"
  type        = string
}

variable "github_oidc_subject" {
  description = "Exact OIDC subject for the production environment, read with: gh api repos/OWNER/REPO/actions/oidc/customization/sub"
  type        = string
}
