# Root module for the dev environment.
# Module wiring: VPC and EKS (PETPLAT-9, PETPLAT-15). RDS and the rest are wired in later epics.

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

# EKS cluster, node group, access entries, add-ons (PETPLAT-15). Dev runs t4g.medium ON_DEMAND nodes
# (min 2, desired 3, max 4), control-plane logs kept 7 days.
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

  # Dev runs no EBS volumes, so one EBS CSI controller replica is enough and saves memory on the
  # small nodes. Prod keeps the module default of 2.
  ebs_csi_controller_replicas = 1

  # Node group sizing. t4g.medium (4 GiB, 17 pods per node) replaces t4g.small: the observability,
  # security and scaling workloads do not fit 3 x t4g.small. The instance type cannot change in place,
  # so Terraform replaces the node group (destroy, then create): planned downtime, 6 vCPUs of the
  # 8 vCPU EC2 quota in use at any time.
  node_instance_types = ["t4g.medium"]
  node_min_size       = 2
  node_max_size       = 4
  node_desired_size   = 3

  log_retention_days = 7

  tags = local.common_tags
}

# ECR repositories, one per service under petclinic-dev/ (PETPLAT-20). MUTABLE tags in dev so a tag
# can be re-pushed during development; prod uses IMMUTABLE.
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
  image_tag_mutability = "MUTABLE"

  tags = local.common_tags
}

# RDS MySQL + master credentials secret petclinic/dev/rds-credentials (PETPLAT-25).
# dev: rebuildable, no final snapshot, secret deleted immediately so the name can be reused.
# Subnets and the RDS security group (3306 from the EKS node SG only) come from the VPC module.
module "rds" {
  source = "../../modules/rds"

  project     = var.project
  environment = var.environment

  subnet_ids        = module.vpc.public_subnet_ids
  security_group_id = module.vpc.rds_sg_id

  engine_version          = "8.4" # LTS; 8.0 standard support ended 2026-07-31
  instance_class          = "db.t4g.micro"
  multi_az                = false
  allocated_storage       = 20
  max_allocated_storage   = 100 # autoscaling enabled; only billed if the disk actually grows
  backup_retention_period = 1   # Free Plan cap (FreeTierRestrictionError at 7); spec/PETPLAT-25 say 7 - restore after upgrading the plan
  skip_final_snapshot     = true

  secret_recovery_window_in_days = 0

  # Bumped 1 -> 2: the secret (first apply) and the DB password (later apply) were generated in
  # separate runs and diverged. Bumping rewrites both from one generated password in one apply.
  password_version = 2

  tags = local.common_tags
}

# Route 53 zone for the dev hostname and its ACM certificate (PETPLAT-28, PETPLAT-32). Only this
# subdomain is delegated; the parent domain stays with its current DNS host (ADR-0016).
module "dns" {
  source = "../../modules/dns"

  project     = var.project
  environment = var.environment

  domain_name         = var.domain_name
  wait_for_validation = var.wait_for_certificate_validation

  tags = local.common_tags
}

# IAM policy and IRSA role of the AWS Load Balancer Controller (PETPLAT-29). The controller is
# installed with scripts/install-lb-controller.sh.
module "lb_controller" {
  source = "../../modules/lb-controller"

  project     = var.project
  environment = var.environment

  oidc_provider_arn = module.eks.oidc_provider_arn
  oidc_provider_url = module.eks.oidc_provider_url

  tags = local.common_tags
}

# Non-RDS secrets (PETPLAT-33): petclinic/dev/openai-api-key and the optional Config Server Git
# credentials. Values are ephemeral and never stored in state (ADR-0017). Dev deletes secrets immediately so the names can be reused.
module "secrets" {
  source = "../../modules/secrets"
  count  = var.enable_app_secrets ? 1 : 0

  project     = var.project
  environment = var.environment

  openai_api_key         = var.openai_api_key
  openai_api_key_version = var.openai_api_key_version

  config_server_git_username = var.config_server_git_username
  config_server_git_password = var.config_server_git_password
  config_server_git_version  = var.config_server_git_version

  recovery_window_in_days = 0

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

  secret_arns = concat([module.rds.secret_arn], flatten(module.secrets[*].secret_arns))

  tags = local.common_tags
}

# GitHub Actions OIDC federation for CI image pushes (PETPLAT-52): role petclinic-github-actions-role,
# trusted only for the one subject in github_subject (the main branch of the application repository,
# immutable subject format; set in the git-ignored terraform.tfvars), allowed to push to the dev ECR
# repositories only. The IAM OIDC provider is account-wide; if one already exists in the account,
# set the variable github_oidc_provider_arn to its ARN instead of creating it. Guide: docs/github-actions-oidc.md.
# Dev only: no Prod role is created.
module "github_oidc" {
  source = "../../modules/github-oidc"

  project     = var.project
  environment = var.environment

  ecr_repository_arns = values(module.ecr.repository_arns)
  oidc_provider_arn   = var.github_oidc_provider_arn
  github_subject      = var.github_subject

  tags = local.common_tags
}

# AWS side of Karpenter (PETPLAT-73, ADR-0018): controller role, node instance profile, interruption
# queue and EventBridge rules. Dev only. The controller and the NodePool are installed separately.
module "karpenter" {
  source = "../../modules/karpenter"

  project     = var.project
  environment = var.environment
  region      = var.aws_region

  cluster_name      = module.eks.cluster_name
  oidc_provider_arn = module.eks.oidc_provider_arn
  oidc_provider_url = module.eks.oidc_provider_url
  node_role_arn     = module.eks.node_role_arn
  node_role_name    = module.eks.node_role_name

  # The account has no EC2 Spot service-linked role yet (PETPLAT-74, ADR-0019).
  create_spot_service_linked_role = true

  tags = local.common_tags
}
