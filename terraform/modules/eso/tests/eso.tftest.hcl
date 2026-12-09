# Tests for the eso module (PETPLAT-37, ADR-0017).
# Run from terraform/modules/eso:
#   terraform init -backend=false
#   terraform test
# Plan-only: the provider skips credential and account checks, so no AWS API is called.

provider "aws" {
  region                      = "eu-central-1"
  access_key                  = "test"
  secret_key                  = "test"
  skip_credentials_validation = true
  skip_requesting_account_id  = true
  skip_metadata_api_check     = true
}

variables {
  environment       = "dev"
  oidc_provider_arn = "arn:aws:iam::123456789012:oidc-provider/oidc.eks.eu-central-1.amazonaws.com/id/TEST"
  oidc_provider_url = "oidc.eks.eu-central-1.amazonaws.com/id/TEST"
  secret_arns = [
    "arn:aws:secretsmanager:eu-central-1:123456789012:secret:petclinic/dev/rds-credentials-AbCdEf",
    "arn:aws:secretsmanager:eu-central-1:123456789012:secret:petclinic/dev/openai-api-key-AbCdEf",
  ]
}

run "trust_limited_to_the_eso_service_account" {
  command = plan

  assert {
    condition = (
      aws_iam_role.this.name == "petclinic-dev-eso-role" &&
      length(jsondecode(aws_iam_role.this.assume_role_policy).Statement) == 1 &&
      jsondecode(aws_iam_role.this.assume_role_policy).Statement[0].Action == "sts:AssumeRoleWithWebIdentity" &&
      jsondecode(aws_iam_role.this.assume_role_policy).Statement[0].Condition.StringEquals["oidc.eks.eu-central-1.amazonaws.com/id/TEST:sub"] == "system:serviceaccount:external-secrets:external-secrets-sa" &&
      jsondecode(aws_iam_role.this.assume_role_policy).Statement[0].Condition.StringEquals["oidc.eks.eu-central-1.amazonaws.com/id/TEST:aud"] == "sts.amazonaws.com"
    )
    error_message = "Only external-secrets/external-secrets-sa may assume the role."
  }
}

run "read_only_on_the_given_secrets" {
  command = plan

  assert {
    condition = (
      length(jsondecode(aws_iam_role_policy.secrets_read.policy).Statement) == 1 &&
      toset(jsondecode(aws_iam_role_policy.secrets_read.policy).Statement[0].Action) == toset(["secretsmanager:GetSecretValue", "secretsmanager:DescribeSecret"]) &&
      toset(jsondecode(aws_iam_role_policy.secrets_read.policy).Statement[0].Resource) == toset(var.secret_arns)
    )
    error_message = "The role may only read exactly the given secrets."
  }
}

run "other_environment_rejected" {
  command = plan

  variables {
    secret_arns = ["arn:aws:secretsmanager:eu-central-1:123456789012:secret:petclinic/prod/rds-credentials-AbCdEf"]
  }

  expect_failures = [var.secret_arns]
}

run "wildcard_rejected" {
  command = plan

  variables {
    secret_arns = ["arn:aws:secretsmanager:eu-central-1:123456789012:secret:petclinic/*"]
  }

  expect_failures = [var.secret_arns]
}

run "empty_list_rejected" {
  command = plan

  variables {
    secret_arns = []
  }

  expect_failures = [var.secret_arns]
}
