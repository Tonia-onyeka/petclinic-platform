# Provider constraints for this module (PETPLAT-5 convention; see CLAUDE.md "Files per module").
# Terraform >= 1.11 and aws >= 5.100 are required for ephemeral variables and the write-only
# secret_string_wo attribute, which keep secret values out of state (as in the rds module).

terraform {
  required_version = ">= 1.11.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 5.100.0, < 6.0"
    }
  }
}
