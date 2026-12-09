# Outputs for the prod environment (PETPLAT-10).

output "vpc_id" {
  description = "VPC ID for the prod environment."
  value       = module.vpc.vpc_id
}

output "public_subnet_ids" {
  description = "Public subnet IDs for the prod environment."
  value       = module.vpc.public_subnet_ids
}

output "eks_cluster_sg_id" {
  description = "EKS cluster security group ID (prod)."
  value       = module.vpc.eks_cluster_sg_id
}

output "eks_node_sg_id" {
  description = "EKS node security group ID (prod)."
  value       = module.vpc.eks_node_sg_id
}

output "rds_sg_id" {
  description = "RDS security group ID (prod)."
  value       = module.vpc.rds_sg_id
}

output "alb_sg_id" {
  description = "ALB security group ID (prod)."
  value       = module.vpc.alb_sg_id
}

# EKS (PETPLAT-17). Module outputs; none is a secret (the CA certificate is public data).

output "eks_cluster_name" {
  description = "EKS cluster name (prod)."
  value       = module.eks.cluster_name
}

output "eks_cluster_arn" {
  description = "EKS cluster ARN (prod)."
  value       = module.eks.cluster_arn
}

output "eks_cluster_endpoint" {
  description = "EKS API server endpoint (prod)."
  value       = module.eks.cluster_endpoint
}

output "eks_cluster_ca_certificate" {
  description = "EKS cluster certificate authority data, base64 (prod)."
  value       = module.eks.cluster_ca_certificate
}

output "eks_oidc_provider_arn" {
  description = "ARN of the IAM OIDC provider for IRSA (prod)."
  value       = module.eks.oidc_provider_arn
}

output "eks_oidc_provider_url" {
  description = "OIDC issuer without https://, for IRSA trust policy conditions (prod)."
  value       = module.eks.oidc_provider_url
}

output "eks_node_group_name" {
  description = "Managed node group name (prod)."
  value       = module.eks.node_group_name
}

output "eks_node_role_arn" {
  description = "Node IAM role ARN (prod)."
  value       = module.eks.node_role_arn
}

output "eks_ebs_csi_role_arn" {
  description = "IRSA role ARN of the EBS CSI driver (prod)."
  value       = module.eks.ebs_csi_role_arn
}

output "kubeconfig_command" {
  description = "Command that adds the prod cluster to the local kubeconfig. Run it as a principal listed in access_entries."
  value       = module.eks.kubeconfig_command
}

# ECR

output "ecr_repository_urls" {
  description = "Map of service name to ECR repository URL (prod)."
  value       = module.ecr.repository_urls
}

output "ecr_repository_arns" {
  description = "Map of service name to ECR repository ARN (prod)."
  value       = module.ecr.repository_arns
}

# RDS (PETPLAT-27). None of these is a secret; the password is never output or stored in state.

output "rds_endpoint" {
  description = "RDS endpoint hostname (prod)."
  value       = module.rds.endpoint
}

output "rds_port" {
  description = "RDS port (prod)."
  value       = module.rds.port
}

output "rds_db_instance_id" {
  description = "RDS instance identifier (prod)."
  value       = module.rds.db_instance_id
}

output "rds_credentials_secret_arn" {
  description = "ARN of the Secrets Manager secret with the RDS master credentials (prod). Used by External Secrets Operator."
  value       = module.rds.secret_arn
}

# Secrets and External Secrets Operator (PETPLAT-33, PETPLAT-37). ARNs only.

output "openai_secret_arn" {
  description = "ARN of the OpenAI API key secret (prod)."
  value       = module.secrets.openai_secret_arn
}

output "config_server_git_username_secret_arn" {
  description = "ARN of the Config Server Git username secret (prod), or null."
  value       = module.secrets.config_server_git_username_secret_arn
}

output "config_server_git_password_secret_arn" {
  description = "ARN of the Config Server Git password secret (prod), or null."
  value       = module.secrets.config_server_git_password_secret_arn
}

output "eso_role_arn" {
  description = "IRSA role ARN of External Secrets Operator (prod)."
  value       = module.eso.role_arn
}
