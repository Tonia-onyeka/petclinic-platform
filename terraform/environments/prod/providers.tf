# AWS provider configuration (PETPLAT-5).
# Required tags are applied to every resource via default_tags.

provider "aws" {
  region = var.aws_region

  default_tags {
    tags = local.common_tags
  }
}
