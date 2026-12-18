# Provider constraints for this module (PETPLAT-5 convention; see CLAUDE.md "Files per module").

terraform {
  required_version = ">= 1.6.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}
