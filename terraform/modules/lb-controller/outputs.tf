# Outputs for the lb-controller module (PETPLAT-29).

output "role_arn" {
  description = "IRSA role ARN, set as the eks.amazonaws.com/role-arn annotation on the controller's service account."
  value       = aws_iam_role.this.arn
}

output "role_name" {
  description = "IRSA role name."
  value       = aws_iam_role.this.name
}

output "policy_arn" {
  description = "ARN of the controller's IAM policy."
  value       = aws_iam_policy.this.arn
}

output "namespace" {
  description = "Namespace of the service account the role trusts."
  value       = local.namespace
}

output "service_account_name" {
  description = "Service account the role trusts."
  value       = local.service_account_name
}
