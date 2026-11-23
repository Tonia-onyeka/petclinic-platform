# Outputs for the vpc module (PETPLAT-6, PETPLAT-8).
# Spec: docs/technical-spec.md#terraform-modules (Module: vpc)

output "vpc_id" {
  description = "VPC ID."
  value       = aws_vpc.this.id
}

output "subnet_ids" {
  description = "Public subnet IDs (alias of public_subnet_ids, per PETPLAT-6 acceptance criteria)."
  value       = aws_subnet.public[*].id
}

output "public_subnet_ids" {
  description = "Public subnet IDs (both AZs)."
  value       = aws_subnet.public[*].id
}

output "internet_gateway_id" {
  description = "Internet gateway ID."
  value       = aws_internet_gateway.this.id
}

output "public_route_table_id" {
  description = "Public route table ID (0.0.0.0/0 -> IGW)."
  value       = aws_route_table.public.id
}

output "eks_cluster_sg_id" {
  description = "EKS cluster (control plane) security group ID."
  value       = aws_security_group.eks_cluster.id
}

output "eks_node_sg_id" {
  description = "EKS node security group ID."
  value       = aws_security_group.eks_node.id
}

output "rds_sg_id" {
  description = "RDS MySQL security group ID."
  value       = aws_security_group.rds.id
}

output "alb_sg_id" {
  description = "ALB security group ID."
  value       = aws_security_group.alb.id
}
