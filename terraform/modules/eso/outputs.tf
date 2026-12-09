# Outputs for the eso module (PETPLAT-37).

output "role_arn" {
  description = "IRSA role ARN for the eks.amazonaws.com/role-arn annotation of the ESO service account."
  value       = aws_iam_role.this.arn
}

output "role_name" {
  description = "IRSA role name."
  value       = aws_iam_role.this.name
}

output "namespace" {
  description = "Namespace of the service account the role trusts."
  value       = local.namespace
}

output "service_account_name" {
  description = "Service account the role trusts."
  value       = local.service_account_name
}
