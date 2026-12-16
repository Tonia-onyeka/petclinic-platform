# Tests for the github-oidc module (PETPLAT-52).
# Run from terraform/modules/github-oidc:
#   terraform init -backend=false
#   terraform test
# Plan-only: the provider skips credential and account checks, so no AWS API is called.
#
# Most runs pass oidc_provider_arn, so the trust policy is fully known at plan time. A provider
# that the module creates has an ARN that is only known after apply.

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
  oidc_provider_arn = "arn:aws:iam::123456789012:oidc-provider/token.actions.githubusercontent.com"
  ecr_repository_arns = [
    "arn:aws:ecr:eu-central-1:123456789012:repository/petclinic-dev/config-server",
    "arn:aws:ecr:eu-central-1:123456789012:repository/petclinic-dev/api-gateway",
  ]
}

run "trust_limited_to_main_branch_of_the_repository" {
  command = plan

  assert {
    condition = (
      aws_iam_role.this.name == "petclinic-github-actions-role" &&
      length(jsondecode(aws_iam_role.this.assume_role_policy).Statement) == 1 &&
      jsondecode(aws_iam_role.this.assume_role_policy).Statement[0].Effect == "Allow" &&
      jsondecode(aws_iam_role.this.assume_role_policy).Statement[0].Action == "sts:AssumeRoleWithWebIdentity" &&
      jsondecode(aws_iam_role.this.assume_role_policy).Statement[0].Principal.Federated == var.oidc_provider_arn &&
      jsondecode(aws_iam_role.this.assume_role_policy).Statement[0].Condition.StringEquals["token.actions.githubusercontent.com:aud"] == "sts.amazonaws.com" &&
      jsondecode(aws_iam_role.this.assume_role_policy).Statement[0].Condition.StringEquals["token.actions.githubusercontent.com:sub"] == "repo:Tonia-onyeka/spring-petclinic-microservices:ref:refs/heads/main"
    )
    error_message = "Only the main branch of Tonia-onyeka/spring-petclinic-microservices may assume the role, with audience sts.amazonaws.com."
  }
}

run "trust_uses_only_string_equals_with_exact_values" {
  command = plan

  assert {
    condition = (
      toset(keys(jsondecode(aws_iam_role.this.assume_role_policy).Statement[0].Condition)) == toset(["StringEquals"]) &&
      toset(keys(jsondecode(aws_iam_role.this.assume_role_policy).Statement[0].Condition.StringEquals)) == toset([
        "token.actions.githubusercontent.com:aud",
        "token.actions.githubusercontent.com:sub",
      ]) &&
      !strcontains(aws_iam_role.this.assume_role_policy, "*")
    )
    error_message = "The trust policy must use StringEquals on aud and sub only, with no wildcard."
  }
}

run "subject_follows_repository_and_branch_variables" {
  command = plan

  variables {
    github_repository = "example-org/example-repo"
    github_branch     = "release"
  }

  assert {
    condition     = output.subject == "repo:example-org/example-repo:ref:refs/heads/release"
    error_message = "The subject must be built from github_repository and github_branch."
  }
}

run "subject_override_for_immutable_format" {
  command = plan

  variables {
    github_subject = "repo:Tonia-onyeka@123456/spring-petclinic-microservices@456789:ref:refs/heads/main"
  }

  assert {
    condition = (
      jsondecode(aws_iam_role.this.assume_role_policy).Statement[0].Condition.StringEquals["token.actions.githubusercontent.com:sub"] == "repo:Tonia-onyeka@123456/spring-petclinic-microservices@456789:ref:refs/heads/main"
    )
    error_message = "github_subject must replace the built subject."
  }
}

run "ecr_push_limited_to_the_given_repositories" {
  command = plan

  assert {
    condition = (
      length(jsondecode(aws_iam_role_policy.ecr_push.policy).Statement) == 2 &&
      jsondecode(aws_iam_role_policy.ecr_push.policy).Statement[1].Effect == "Allow" &&
      toset(jsondecode(aws_iam_role_policy.ecr_push.policy).Statement[1].Action) == toset([
        "ecr:BatchCheckLayerAvailability",
        "ecr:InitiateLayerUpload",
        "ecr:UploadLayerPart",
        "ecr:CompleteLayerUpload",
        "ecr:PutImage",
        "ecr:BatchGetImage",
      ]) &&
      toset(jsondecode(aws_iam_role_policy.ecr_push.policy).Statement[1].Resource) == toset(var.ecr_repository_arns)
    )
    error_message = "Push actions must be limited to exactly the given repository ARNs."
  }
}

run "authorization_token_is_the_only_wildcard_resource" {
  command = plan

  assert {
    condition = (
      jsondecode(aws_iam_role_policy.ecr_push.policy).Statement[0].Effect == "Allow" &&
      toset(jsondecode(aws_iam_role_policy.ecr_push.policy).Statement[0].Action) == toset(["ecr:GetAuthorizationToken"]) &&
      jsondecode(aws_iam_role_policy.ecr_push.policy).Statement[0].Resource == "*" &&
      jsondecode(aws_iam_role_policy.ecr_push.policy).Statement[1].Resource != "*"
    )
    error_message = "ecr:GetAuthorizationToken is the only action on Resource *; it must be allowed alone."
  }
}

run "no_wildcard_or_delete_actions" {
  command = plan

  assert {
    condition = alltrue([
      for s in jsondecode(aws_iam_role_policy.ecr_push.policy).Statement :
      alltrue([for a in s.Action : !strcontains(a, "*") && !startswith(a, "ecr:Delete")])
    ])
    error_message = "The role must hold no wildcard action and no delete action."
  }
}

run "provider_created_when_none_supplied" {
  command = plan

  variables {
    oidc_provider_arn = null
  }

  assert {
    condition = (
      length(aws_iam_openid_connect_provider.github) == 1 &&
      aws_iam_openid_connect_provider.github[0].url == "https://token.actions.githubusercontent.com" &&
      toset(aws_iam_openid_connect_provider.github[0].client_id_list) == toset(["sts.amazonaws.com"])
    )
    error_message = "Without oidc_provider_arn the module must create the GitHub provider with audience sts.amazonaws.com."
  }
}

run "existing_provider_is_reused" {
  command = plan

  assert {
    condition     = length(aws_iam_openid_connect_provider.github) == 0
    error_message = "With oidc_provider_arn set, no second provider may be created."
  }
}

run "required_tags_set_on_the_role" {
  command = plan

  assert {
    condition = (
      aws_iam_role.this.tags["Project"] == "petclinic" &&
      aws_iam_role.this.tags["Environment"] == "dev" &&
      aws_iam_role.this.tags["ManagedBy"] == "terraform"
    )
    error_message = "The role must carry the mandatory tags."
  }
}

run "wildcard_repository_rejected" {
  command = plan

  variables {
    github_repository = "Tonia-onyeka/*"
  }

  expect_failures = [var.github_repository]
}

run "wildcard_branch_rejected" {
  command = plan

  variables {
    github_branch = "*"
  }

  expect_failures = [var.github_branch]
}

run "wildcard_subject_rejected" {
  command = plan

  variables {
    github_subject = "repo:Tonia-onyeka/*:ref:refs/heads/main"
  }

  expect_failures = [var.github_subject]
}

run "other_environment_repository_rejected" {
  command = plan

  variables {
    ecr_repository_arns = ["arn:aws:ecr:eu-central-1:123456789012:repository/petclinic-prod/config-server"]
  }

  expect_failures = [var.ecr_repository_arns]
}

run "wildcard_repository_arn_rejected" {
  command = plan

  variables {
    ecr_repository_arns = ["arn:aws:ecr:eu-central-1:123456789012:repository/petclinic-dev/*"]
  }

  expect_failures = [var.ecr_repository_arns]
}

run "empty_repository_list_rejected" {
  command = plan

  variables {
    ecr_repository_arns = []
  }

  expect_failures = [var.ecr_repository_arns]
}

run "unrelated_provider_arn_rejected" {
  command = plan

  variables {
    oidc_provider_arn = "arn:aws:iam::123456789012:oidc-provider/oidc.eks.eu-central-1.amazonaws.com/id/TEST"
  }

  expect_failures = [var.oidc_provider_arn]
}

run "invalid_environment_rejected" {
  command = plan

  variables {
    environment = "staging"
  }

  # Only var.environment is reported. The ecr_repository_arns validation reads var.environment, so
  # it is not evaluated while var.environment is invalid. That cross-variable check is covered by
  # other_environment_repository_rejected.
  expect_failures = [var.environment]
}
