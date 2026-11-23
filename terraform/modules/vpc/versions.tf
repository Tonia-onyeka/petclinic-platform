# Provider constraints for this module (PETPLAT-5 convention; see CLAUDE.md "Files per module").

terraform {
  required_version = ">= 1.6.0"

  required_providers {
    aws = {
      source = "hashicorp/aws"
      # >= 5.31 is required for aws_vpc_security_group_{ingress,egress}_rule.
      version = ">= 5.31, < 6.0"
    }
  }
}
