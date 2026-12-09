# Outputs for the rds module (PETPLAT-22, PETPLAT-23).

output "endpoint" {
  description = "RDS endpoint hostname (no port). JDBC URL: jdbc:mysql://<endpoint>:3306/petclinic."
  value       = aws_db_instance.this.address
}

output "port" {
  description = "RDS port."
  value       = aws_db_instance.this.port
}

output "db_instance_id" {
  description = "RDS instance identifier."
  value       = aws_db_instance.this.identifier
}

output "db_name" {
  description = "Name of the shared database."
  value       = aws_db_instance.this.db_name
}

output "secret_arn" {
  description = "ARN of the Secrets Manager secret holding the master credentials (for External Secrets Operator). The ARN is not sensitive; the secret value is never output."
  value       = aws_secretsmanager_secret.rds_credentials.arn
}

output "secret_name" {
  description = "Name of the credentials secret (petclinic/{env}/rds-credentials)."
  value       = aws_secretsmanager_secret.rds_credentials.name
}
