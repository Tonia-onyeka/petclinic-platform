# Outputs for the ecr module (PETPLAT-18).

output "repository_urls" {
  description = "Map of service name to ECR repository URL."
  value       = { for name, repo in aws_ecr_repository.this : name => repo.repository_url }
}

output "repository_arns" {
  description = "Map of service name to ECR repository ARN."
  value       = { for name, repo in aws_ecr_repository.this : name => repo.arn }
}
