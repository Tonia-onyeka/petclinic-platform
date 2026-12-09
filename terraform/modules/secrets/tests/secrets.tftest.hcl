# Tests for the secrets module (PETPLAT-33, ADR-0017).
# Run from terraform/modules/secrets:
#   terraform init -backend=false
#   terraform test
# Plan-only: the provider skips credential and account checks, so no AWS API is called.
# Secret values below are obvious fixtures. Write-only attributes cannot be asserted on.

provider "aws" {
  region                      = "eu-central-1"
  access_key                  = "test"
  secret_key                  = "test"
  skip_credentials_validation = true
  skip_requesting_account_id  = true
  skip_metadata_api_check     = true
}

variables {
  environment = "dev"
}

run "default_creates_only_the_openai_secret_without_a_value" {
  command = plan

  assert {
    condition     = aws_secretsmanager_secret.openai_api_key.name == "petclinic/dev/openai-api-key"
    error_message = "The OpenAI secret must be named petclinic/{env}/openai-api-key."
  }

  assert {
    condition = (
      length(aws_secretsmanager_secret_version.openai_api_key) == 0 &&
      length(aws_secretsmanager_secret.config_server_git_username) == 0 &&
      length(aws_secretsmanager_secret.config_server_git_password) == 0
    )
    error_message = "No value and no Git secrets may be created by default."
  }

  assert {
    condition = (
      aws_secretsmanager_secret.openai_api_key.tags["Project"] == "petclinic" &&
      aws_secretsmanager_secret.openai_api_key.tags["Environment"] == "dev" &&
      aws_secretsmanager_secret.openai_api_key.tags["ManagedBy"] == "terraform"
    )
    error_message = "Mandatory tags are missing."
  }
}

run "value_written_when_version_set" {
  command = plan

  variables {
    openai_api_key_version = 1
    openai_api_key         = "test-fixture-not-a-key"
  }

  assert {
    condition     = aws_secretsmanager_secret_version.openai_api_key[0].secret_string_wo_version == 1
    error_message = "A secret version must be planned."
  }
}

run "version_without_value_rejected" {
  command = plan

  variables {
    openai_api_key_version = 1
  }

  expect_failures = [var.openai_api_key]
}

run "blank_value_rejected" {
  command = plan

  variables {
    openai_api_key_version = 1
    openai_api_key         = "   "
  }

  expect_failures = [var.openai_api_key]
}

run "git_secrets_optional" {
  command = plan

  variables {
    environment                = "prod"
    recovery_window_in_days    = 30
    config_server_git_version  = 1
    config_server_git_username = "test-fixture-user"
    config_server_git_password = "test-fixture-password"
  }

  assert {
    condition = (
      aws_secretsmanager_secret.config_server_git_username[0].name == "petclinic/prod/config-server/git-username" &&
      aws_secretsmanager_secret.config_server_git_password[0].name == "petclinic/prod/config-server/git-password"
    )
    error_message = "Git secrets must use the environment's names."
  }
}

run "git_version_without_values_rejected" {
  command = plan

  variables {
    config_server_git_version = 1
  }

  expect_failures = [var.config_server_git_username, var.config_server_git_password]
}

run "git_blank_password_rejected" {
  command = plan

  variables {
    config_server_git_version  = 1
    config_server_git_username = "test-fixture-user"
    config_server_git_password = "   "
  }

  expect_failures = [var.config_server_git_password]
}

run "negative_openai_version_rejected" {
  command = plan

  variables {
    openai_api_key_version = -1
    openai_api_key         = "test-fixture-not-a-key"
  }

  expect_failures = [var.openai_api_key_version]
}

run "fractional_git_version_rejected" {
  command = plan

  variables {
    config_server_git_version  = 1.5
    config_server_git_username = "test-fixture-user"
    config_server_git_password = "test-fixture-password"
  }

  expect_failures = [var.config_server_git_version]
}

run "short_recovery_window_rejected" {
  command = plan

  variables {
    recovery_window_in_days = 3
  }

  expect_failures = [var.recovery_window_in_days]
}
