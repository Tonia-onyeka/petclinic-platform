# AWS provider configuration (PETPLAT-5).
# Required tags are applied to every resource via default_tags.

provider "aws" {
  region = var.aws_region

  # Refuse to plan or apply with credentials of any other account.
  allowed_account_ids = ["008093101263"]

  default_tags {
    tags = local.common_tags
  }
}
