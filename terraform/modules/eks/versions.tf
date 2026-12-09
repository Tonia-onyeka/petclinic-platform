# Provider constraints for this module (PETPLAT-5 convention; see CLAUDE.md "Files per module").
# Spec: docs/technical-spec.md#terraform-modules (Module: eks). Locked version: 5.100.0; no 6.x.

terraform {
  required_version = ">= 1.6.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 5.100.0, < 6.0"
    }
  }
}
