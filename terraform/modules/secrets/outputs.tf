# Outputs for the secrets module (PETPLAT-33). ARNs and names only; values are never output.

output "openai_secret_arn" {
  description = "ARN of the OpenAI API key secret."
  value       = aws_secretsmanager_secret.openai_api_key.arn
}

output "openai_secret_name" {
  description = "Name of the OpenAI API key secret (petclinic/{env}/openai-api-key)."
  value       = aws_secretsmanager_secret.openai_api_key.name
}

output "config_server_git_username_secret_arn" {
  description = "ARN of the Config Server Git username secret, or null when it is not created."
  value       = one(aws_secretsmanager_secret.config_server_git_username[*].arn)
}

output "config_server_git_password_secret_arn" {
  description = "ARN of the Config Server Git password secret, or null when it is not created."
  value       = one(aws_secretsmanager_secret.config_server_git_password[*].arn)
}

output "secret_arns" {
  description = "ARNs of every secret this module creates, for read permissions (eso module)."
  value = concat(
    [aws_secretsmanager_secret.openai_api_key.arn],
    aws_secretsmanager_secret.config_server_git_username[*].arn,
    aws_secretsmanager_secret.config_server_git_password[*].arn,
  )
}
