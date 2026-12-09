# Tests for the lb-controller module (PETPLAT-29).
# Run from terraform/modules/lb-controller:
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
}

run "names_follow_the_convention" {
  command = plan

  assert {
    condition = (
      aws_iam_role.this.name == "petclinic-dev-lb-controller-role" &&
      aws_iam_policy.this.name == "petclinic-dev-lb-controller-policy"
    )
    error_message = "Role and policy names must follow petclinic-{env}-lb-controller-{role,policy}."
  }
}

run "trust_limited_to_the_controller_service_account" {
  command = plan

  assert {
    condition = (
      jsondecode(aws_iam_role.this.assume_role_policy).Statement[0].Condition.StringEquals["oidc.eks.eu-central-1.amazonaws.com/id/TEST:sub"] == "system:serviceaccount:kube-system:aws-load-balancer-controller" &&
      jsondecode(aws_iam_role.this.assume_role_policy).Statement[0].Condition.StringEquals["oidc.eks.eu-central-1.amazonaws.com/id/TEST:aud"] == "sts.amazonaws.com"
    )
    error_message = "The trust policy must restrict both the service account (sub) and the audience (aud)."
  }

  assert {
    condition = (
      length(jsondecode(aws_iam_role.this.assume_role_policy).Statement) == 1 &&
      jsondecode(aws_iam_role.this.assume_role_policy).Statement[0].Action == "sts:AssumeRoleWithWebIdentity" &&
      jsondecode(aws_iam_role.this.assume_role_policy).Statement[0].Principal.Federated == var.oidc_provider_arn
    )
    error_message = "Only web identity federation through the cluster OIDC provider may assume the role."
  }
}

run "policy_has_no_full_wildcard_action" {
  command = plan

  assert {
    condition = alltrue(flatten([
      for s in jsondecode(aws_iam_policy.this.policy).Statement : [
        for a in flatten([s.Action]) : a != "*" && !endswith(a, ":*")
      ]
    ]))
    error_message = "The policy must list specific actions; no * or service:* actions."
  }
}

run "https_issuer_rejected" {
  command = plan

  variables {
    oidc_provider_url = "https://oidc.eks.eu-central-1.amazonaws.com/id/TEST"
  }

  expect_failures = [var.oidc_provider_url]
}
