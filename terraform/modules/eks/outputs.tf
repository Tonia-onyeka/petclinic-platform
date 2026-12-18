# Outputs for the eks module (PETPLAT-12).
# Spec: docs/technical-spec.md#terraform-modules (Module: eks)
#
# PETPLAT-12: cluster and OIDC outputs. PETPLAT-13: node group outputs.
# PETPLAT-14: kubeconfig_command. PETPLAT-84: ebs_csi_role_arn (end of file).

output "cluster_name" {
  description = "EKS cluster name."
  value       = aws_eks_cluster.this.name
}

output "cluster_arn" {
  description = "EKS cluster ARN."
  value       = aws_eks_cluster.this.arn
}

output "cluster_endpoint" {
  description = "EKS API server endpoint URL."
  value       = aws_eks_cluster.this.endpoint
}

output "cluster_ca_certificate" {
  description = "Cluster certificate authority data (base64). Public data, not a secret."
  value       = aws_eks_cluster.this.certificate_authority[0].data
}

output "cluster_security_group_id" {
  description = "ID of the security group EKS creates and manages for the cluster (separate from the Terraform cluster SG passed in as cluster_sg_id)."
  value       = aws_eks_cluster.this.vpc_config[0].cluster_security_group_id
}

output "oidc_provider_arn" {
  description = "ARN of the IAM OIDC provider, used as the Federated principal in IRSA trust policies."
  value       = aws_iam_openid_connect_provider.cluster.arn
}

output "oidc_provider_url" {
  description = "OIDC issuer URL without the https:// prefix, as used in the :sub and :aud condition keys of IRSA trust policies."
  value       = local.oidc_issuer_host
}

# Managed node group (PETPLAT-13).

output "node_group_name" {
  description = "Managed node group name."
  value       = aws_eks_node_group.this.node_group_name
}

output "node_role_arn" {
  description = "Node IAM role ARN."
  value       = aws_iam_role.node.arn
}

output "node_role_name" {
  description = "Node IAM role name."
  value       = aws_iam_role.node.name
}

# Cluster access (PETPLAT-14).

output "kubeconfig_command" {
  description = "Command that adds this cluster to the local kubeconfig. Run it as a principal listed in access_entries."
  value       = "aws eks update-kubeconfig --name ${aws_eks_cluster.this.name} --region ${data.aws_region.current.name}"
}

# EKS add-ons (PETPLAT-84).

output "ebs_csi_role_arn" {
  description = "ARN of the IRSA role used by the EBS CSI driver controller."
  value       = aws_iam_role.ebs_csi.arn
}

# Optional second managed node group (blue-green instance type change). null when disabled.

output "additional_node_group_name" {
  description = "Name of the additional managed node group, or null when additional_node_group is not set."
  value       = one(aws_eks_node_group.additional[*].node_group_name)
}
