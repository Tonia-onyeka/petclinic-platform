# Root module for the dev environment.
# Module wiring: VPC (PETPLAT-9). EKS, RDS, etc. are wired in later epics.

locals {
  # Required tags on every AWS resource (docs/technical-spec.md#required-tags).
  common_tags = {
    Project     = var.project
    Environment = var.environment
    ManagedBy   = "terraform"
  }
}

module "vpc" {
  source = "../../modules/vpc"

  project             = var.project
  environment         = var.environment
  vpc_cidr            = "10.0.0.0/16"
  public_subnet_cidrs = ["10.0.1.0/24", "10.0.2.0/24"]
  availability_zones  = ["eu-central-1a", "eu-central-1b"]
  tags                = local.common_tags
}
