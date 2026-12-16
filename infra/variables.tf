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
