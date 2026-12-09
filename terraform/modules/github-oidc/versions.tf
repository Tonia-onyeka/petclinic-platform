# Provider constraints for this module (PETPLAT-5 convention; see CLAUDE.md "Files per module").
# Terraform >= 1.9: the ecr_repository_arns validation refers to other variables.

terraform {
  required_version = ">= 1.9.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 5.100.0, < 6.0"
    }
  }
}
