# Provider and Terraform version constraints (PETPLAT-5).
# Spec: docs/technical-spec.md#general-project-parameters

terraform {
  required_version = ">= 1.11.0" # write-only attributes (RDS password)

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 5.100.0, < 6.0" # password_wo / secret_string_wo need 5.100+
    }
    random = {
      source  = "hashicorp/random"
      version = ">= 3.7.0, < 4.0" # ephemeral random_password needs 3.7+
    }
  }
}
