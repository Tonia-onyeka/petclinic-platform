# Provider constraints for this module (PETPLAT-5 convention; see CLAUDE.md "Files per module").
# Terraform >= 1.11 is required for write-only attributes; random >= 3.7 for the ephemeral
# random_password; aws >= 5.100 for aws_db_instance.password_wo and secret_string_wo.

terraform {
  required_version = ">= 1.11.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 5.100.0, < 6.0"
    }
    random = {
      source  = "hashicorp/random"
      version = ">= 3.7.0, < 4.0"
    }
  }
}
