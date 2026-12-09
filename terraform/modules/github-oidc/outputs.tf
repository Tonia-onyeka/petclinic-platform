# Outputs for the github-oidc module (PETPLAT-52). None is a secret.

output "role_arn" {
  description = "ARN of the GitHub Actions role. Store it as the GitHub Secret AWS_ROLE_ARN in the application repository."
  value       = aws_iam_role.this.arn
}

output "role_name" {
  description = "Name of the GitHub Actions role."
  value       = aws_iam_role.this.name
}

output "oidc_provider_arn" {
  description = "ARN of the GitHub OIDC provider used by the role (created here or supplied)."
  value       = local.provider_arn
}

output "subject" {
  description = "The exact OIDC subject the role trusts."
  value       = local.subject
}
