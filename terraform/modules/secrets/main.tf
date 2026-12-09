# Non-RDS application secrets in AWS Secrets Manager (PETPLAT-33).
# Spec: docs/technical-spec.md#secrets-management. Decisions: ADR-0017.
#
# The RDS credentials (petclinic/{env}/rds-credentials) belong to the rds module (PETPLAT-23) and
# must not be created here. All secrets use the default AWS managed key (aws/secretsmanager).

locals {
  name_prefix = "${var.project}/${var.environment}"

  # Mandatory tags always win over caller-supplied tags.
  common_tags = merge(var.tags, {
    Project     = var.project
    Environment = var.environment
    ManagedBy   = "terraform"
  })
}

# --- OpenAI API key (genai-service) ---------------------------------------------------------

resource "aws_secretsmanager_secret" "openai_api_key" {
  name                    = "${local.name_prefix}/openai-api-key"
  description             = "OpenAI API key for genai-service (plaintext value)."
  recovery_window_in_days = var.recovery_window_in_days

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}/openai-api-key"
  })
}

resource "aws_secretsmanager_secret_version" "openai_api_key" {
  count = var.openai_api_key_version > 0 ? 1 : 0

  secret_id                = aws_secretsmanager_secret.openai_api_key.id
  secret_string_wo         = var.openai_api_key
  secret_string_wo_version = var.openai_api_key_version
}

# --- Config Server Git credentials (optional) -----------------------------------------------

resource "aws_secretsmanager_secret" "config_server_git_username" {
  count = var.config_server_git_version > 0 ? 1 : 0

  name                    = "${local.name_prefix}/config-server/git-username"
  description             = "Git username for the Config Server repository."
  recovery_window_in_days = var.recovery_window_in_days

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}/config-server/git-username"
  })
}

resource "aws_secretsmanager_secret_version" "config_server_git_username" {
  count = var.config_server_git_version > 0 ? 1 : 0

  secret_id                = aws_secretsmanager_secret.config_server_git_username[0].id
  secret_string_wo         = var.config_server_git_username
  secret_string_wo_version = var.config_server_git_version
}

resource "aws_secretsmanager_secret" "config_server_git_password" {
  count = var.config_server_git_version > 0 ? 1 : 0

  name                    = "${local.name_prefix}/config-server/git-password"
  description             = "Git password or access token for the Config Server repository."
  recovery_window_in_days = var.recovery_window_in_days

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}/config-server/git-password"
  })
}

resource "aws_secretsmanager_secret_version" "config_server_git_password" {
  count = var.config_server_git_version > 0 ? 1 : 0

  secret_id                = aws_secretsmanager_secret.config_server_git_password[0].id
  secret_string_wo         = var.config_server_git_password
  secret_string_wo_version = var.config_server_git_version
}
