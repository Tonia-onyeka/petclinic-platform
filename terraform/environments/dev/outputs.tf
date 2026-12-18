# Outputs for the dev environment (PETPLAT-9).

output "vpc_id" {
  description = "VPC ID for the dev environment."
  value       = module.vpc.vpc_id
}

output "public_subnet_ids" {
  description = "Public subnet IDs for the dev environment."
  value       = module.vpc.public_subnet_ids
}

output "eks_cluster_sg_id" {
  description = "EKS cluster security group ID (dev)."
  value       = module.vpc.eks_cluster_sg_id
}

output "eks_node_sg_id" {
  description = "EKS node security group ID (dev)."
  value       = module.vpc.eks_node_sg_id
}

output "rds_sg_id" {
  description = "RDS security group ID (dev)."
  value       = module.vpc.rds_sg_id
}

output "alb_sg_id" {
  description = "ALB security group ID (dev)."
  value       = module.vpc.alb_sg_id
}

# EKS (PETPLAT-15). Module outputs; none is a secret (the CA certificate is public data).

output "eks_cluster_name" {
  description = "EKS cluster name (dev)."
  value       = module.eks.cluster_name
}

output "eks_cluster_arn" {
  description = "EKS cluster ARN (dev)."
  value       = module.eks.cluster_arn
}

output "eks_cluster_endpoint" {
  description = "EKS API server endpoint (dev)."
  value       = module.eks.cluster_endpoint
}

output "eks_cluster_ca_certificate" {
  description = "EKS cluster certificate authority data, base64 (dev)."
  value       = module.eks.cluster_ca_certificate
}

output "eks_oidc_provider_arn" {
  description = "ARN of the IAM OIDC provider for IRSA (dev)."
  value       = module.eks.oidc_provider_arn
}

output "eks_oidc_provider_url" {
  description = "OIDC issuer without https://, for IRSA trust policy conditions (dev)."
  value       = module.eks.oidc_provider_url
}

output "eks_node_group_name" {
  description = "Managed node group name (dev)."
  value       = module.eks.node_group_name
}

output "eks_additional_node_group_name" {
  description = "Additional managed node group name (dev), or null when not enabled."
  value       = module.eks.additional_node_group_name
}

output "eks_node_role_arn" {
  description = "Node IAM role ARN (dev)."
  value       = module.eks.node_role_arn
}

output "eks_ebs_csi_role_arn" {
  description = "IRSA role ARN of the EBS CSI driver (dev)."
  value       = module.eks.ebs_csi_role_arn
}

output "kubeconfig_command" {
  description = "Command that adds the dev cluster to the local kubeconfig. Run it as a principal listed in access_entries."
  value       = module.eks.kubeconfig_command
}

# ECR (PETPLAT-20).

output "ecr_repository_urls" {
  description = "Map of service name to ECR repository URL (dev)."
  value       = module.ecr.repository_urls
}

output "ecr_repository_arns" {
  description = "Map of service name to ECR repository ARN (dev)."
  value       = module.ecr.repository_arns
}

# RDS (PETPLAT-25). None of these is a secret; the password is never output or stored in state.

output "rds_endpoint" {
  description = "RDS endpoint hostname (dev)."
  value       = module.rds.endpoint
}

output "rds_port" {
  description = "RDS port (dev)."
  value       = module.rds.port
}

output "rds_db_instance_id" {
  description = "RDS instance identifier (dev)."
  value       = module.rds.db_instance_id
}

output "rds_credentials_secret_arn" {
  description = "ARN of the Secrets Manager secret with the RDS master credentials (dev). Used by External Secrets Operator."
  value       = module.rds.secret_arn
}

# DNS and Ingress (PETPLAT-28, PETPLAT-29, PETPLAT-31, PETPLAT-32).

output "dns_zone_id" {
  description = "Route 53 hosted zone ID of the dev subdomain."
  value       = module.dns.zone_id
}

output "dns_zone_name_servers" {
  description = "Name servers to add as NS records for the dev subdomain at the parent domain's DNS host."
  value       = module.dns.zone_name_servers
}

output "acm_certificate_arn" {
  description = "ACM certificate ARN for the dev hostname."
  value       = module.dns.certificate_arn
}

output "lb_controller_role_arn" {
  description = "IRSA role ARN of the AWS Load Balancer Controller (dev)."
  value       = module.lb_controller.role_arn
}

output "alb_record_fqdn" {
  description = "Name of the ALB alias record, or null while create_alb_record is false."
  value       = one(aws_route53_record.alb_alias[*].fqdn)
}

# Secrets and External Secrets Operator (PETPLAT-33, PETPLAT-37). ARNs only.

output "openai_secret_arn" {
  description = "ARN of the OpenAI API key secret (dev), or null."
  value       = one(module.secrets[*].openai_secret_arn)
}

output "config_server_git_username_secret_arn" {
  description = "ARN of the Config Server Git username secret (dev), or null."
  value       = one(module.secrets[*].config_server_git_username_secret_arn)
}

output "config_server_git_password_secret_arn" {
  description = "ARN of the Config Server Git password secret (dev), or null."
  value       = one(module.secrets[*].config_server_git_password_secret_arn)
}

output "eso_role_arn" {
  description = "IRSA role ARN of External Secrets Operator (dev)."
  value       = module.eso.role_arn
}

output "github_actions_role_arn" {
  description = "ARN of the GitHub Actions OIDC role (petclinic-github-actions-role). Set it as the GitHub Secret AWS_ROLE_ARN in the application repository. Not a secret."
  value       = module.github_oidc.role_arn
}

# Karpenter (PETPLAT-73): inputs of the Helm release and the EC2NodeClass.
output "karpenter_version" {
  description = "Karpenter chart version the dev permissions were written for."
  value       = module.karpenter.karpenter_version
}

output "karpenter_role_arn" {
  description = "IRSA role ARN of the Karpenter controller (dev)."
  value       = module.karpenter.karpenter_role_arn
}

output "karpenter_queue_name" {
  description = "Karpenter interruption queue name (dev)."
  value       = module.karpenter.karpenter_queue_name
}

output "karpenter_instance_profile_name" {
  description = "Instance profile for Karpenter nodes (dev)."
  value       = module.karpenter.karpenter_instance_profile_name
}
