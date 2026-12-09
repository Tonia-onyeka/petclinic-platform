# Root module for the prod environment.
# Module wiring: VPC, EKS and ECR (PETPLAT-10, PETPLAT-17, PETPLAT-20). RDS and the rest are wired in later epics. Prod is plan-only.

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
  vpc_cidr            = "10.1.0.0/16"
  public_subnet_cidrs = ["10.1.1.0/24", "10.1.2.0/24"]
  availability_zones  = ["eu-central-1a", "eu-central-1b"]
  tags                = local.common_tags
}

# EKS cluster, node group, access entries, add-ons (PETPLAT-17). Same sizing as dev, as the spec
# says (t4g.small ON_DEMAND, 2/2/4 nodes, module defaults); control-plane logs kept 30 days.
# PROD IS PLAN-ONLY: do not apply this environment without explicit approval.
module "eks" {
  source = "../../modules/eks"

  project         = var.project
  environment     = var.environment
  cluster_version = var.cluster_version

  subnet_ids    = module.vpc.public_subnet_ids
  cluster_sg_id = module.vpc.eks_cluster_sg_id
  node_sg_id    = module.vpc.eks_node_sg_id

  public_access_cidrs = var.public_access_cidrs
  access_entries      = var.access_entries
  addon_versions      = var.addon_versions

  # Node group sizing, as PETPLAT-17 states it (identical to dev and to the module defaults,
  # written out so the environment shows what it deploys).
  node_instance_types = ["t4g.small"]
  node_min_size       = 2
  node_max_size       = 4
  node_desired_size   = 2

  log_retention_days = 30

  tags = local.common_tags
}

# ECR repositories, one per service under petclinic-prod/. IMMUTABLE tags in prod so a deployed
# tag cannot be overwritten; dev uses MUTABLE. PROD IS PLAN-ONLY: do not apply without approval.
module "ecr" {
  source = "../../modules/ecr"

  project     = var.project
  environment = var.environment
  service_names = [
    "config-server",
    "discovery-server",
    "api-gateway",
    "customers-service",
    "visits-service",
    "vets-service",
    "genai-service",
    "admin-server",
  ]
  image_tag_mutability = "IMMUTABLE"

  tags = local.common_tags
}

# RDS MySQL + master credentials secret petclinic/prod/rds-credentials (PETPLAT-27).
# PROD IS PLAN-ONLY: do not apply without approval. Single-AZ and db.t4g.micro are cost choices for this learning project; real production would use Multi-AZ, a larger class and gp3 (spec: RDS Database). Deletion protection is enabled; to destroy prod, first set it to false and apply (docs/adr/0015-rds-backup-and-storage-deviations.md).
# Subnets and the RDS security group (3306 from the EKS node SG only) come from the VPC module.
module "rds" {
  source = "../../modules/rds"

  project     = var.project
  environment = var.environment

  subnet_ids        = module.vpc.public_subnet_ids
  security_group_id = module.vpc.rds_sg_id

  instance_class          = "db.t4g.micro"
  multi_az                = false
  allocated_storage       = 20
  max_allocated_storage   = 100 # autoscaling enabled; only billed if the disk actually grows
  backup_retention_period = 30
  skip_final_snapshot     = false
  deletion_protection     = true # prod only; see docs/adr/0015-rds-backup-and-storage-deviations.md

  secret_recovery_window_in_days = 30

  tags = local.common_tags
}

# Non-RDS secrets (PETPLAT-33): petclinic/prod/openai-api-key and the optional Config Server Git
# credentials. Values are ephemeral and never stored in state (ADR-0017). Prod keeps deleted secrets for 30 days. PROD IS PLAN-ONLY.
module "secrets" {
  source = "../../modules/secrets"

  project     = var.project
  environment = var.environment

  openai_api_key         = var.openai_api_key
  openai_api_key_version = var.openai_api_key_version

  config_server_git_username = var.config_server_git_username
  config_server_git_password = var.config_server_git_password
  config_server_git_version  = var.config_server_git_version

  recovery_window_in_days = 30

  tags = local.common_tags
}

# IRSA role of External Secrets Operator (PETPLAT-37): read access to this environment's secrets
# only, listed by exact ARN. The operator is installed with scripts/install-eso.sh.
module "eso" {
  source = "../../modules/eso"

  project     = var.project
  environment = var.environment

  oidc_provider_arn = module.eks.oidc_provider_arn
  oidc_provider_url = module.eks.oidc_provider_url

  secret_arns = concat([module.rds.secret_arn], module.secrets.secret_arns)

  tags = local.common_tags
}
