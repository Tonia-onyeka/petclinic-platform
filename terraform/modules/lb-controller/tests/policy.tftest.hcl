# Tests for the reduced controller policy and the Helm settings it depends on (PETPLAT-29, ADR-0016).
# Run from terraform/modules/lb-controller:
#   terraform init -backend=false
#   terraform test
# Plan-only: the provider skips credential and account checks, so no AWS API is called.
# Reads k8s/platform/aws-load-balancer-controller/values.yaml, so run it inside the repository.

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

run "removed_write_actions_are_absent" {
  command = plan

  assert {
    condition = length(setintersection(
      toset(flatten([for s in jsondecode(aws_iam_policy.this.policy).Statement : flatten([s.Action])])),
      toset([
        "ec2:AuthorizeSecurityGroupIngress",
        "ec2:RevokeSecurityGroupIngress",
        "ec2:CreateSecurityGroup",
        "ec2:DeleteSecurityGroup",
        "ec2:CreateTags",
        "ec2:DeleteTags",
        "waf-regional:AssociateWebACL",
        "waf-regional:DisassociateWebACL",
        "wafv2:AssociateWebACL",
        "wafv2:DisassociateWebACL",
        "shield:CreateProtection",
        "shield:DeleteProtection",
        "elasticloadbalancing:SetWebAcl",
      ])
    )) == 0
    error_message = "Security group, WAF and Shield write actions must not be granted (ADR-0016)."
  }

  # Catches any other write that a future policy update might bring back.
  assert {
    condition = alltrue([
      for a in flatten([for s in jsondecode(aws_iam_policy.this.policy).Statement : flatten([s.Action])]) :
      can(regex("^[a-z0-9-]+:(Describe|Get|List)", a))
      if can(regex("^(ec2|waf|waf-regional|wafv2|shield):", a))
    ])
    error_message = "Only read actions are allowed for EC2, WAF and Shield."
  }
}

run "only_removals_compared_with_upstream" {
  command = plan

  assert {
    condition = toset(flatten([for s in jsondecode(aws_iam_policy.this.policy).Statement : flatten([s.Action])])) == setsubtract(
      toset(flatten([for s in jsondecode(file("${path.module}/iam_policy.upstream-v3.6.3.json")).Statement : flatten([s.Action])])),
      toset([
        "ec2:AuthorizeSecurityGroupIngress", "ec2:RevokeSecurityGroupIngress", "ec2:CreateSecurityGroup",
        "ec2:DeleteSecurityGroup", "ec2:CreateTags", "ec2:DeleteTags",
        "waf-regional:AssociateWebACL", "waf-regional:DisassociateWebACL",
        "wafv2:AssociateWebACL", "wafv2:DisassociateWebACL",
        "shield:CreateProtection", "shield:DeleteProtection", "elasticloadbalancing:SetWebAcl",
      ])
    )
    error_message = "The policy must equal the upstream policy minus exactly the documented actions."
  }

  # Every remaining statement keeps an upstream statement's effect, resources and condition and
  # grants no action that statement did not grant.
  assert {
    condition = alltrue([
      for s in jsondecode(aws_iam_policy.this.policy).Statement : anytrue([
        for u in jsondecode(file("${path.module}/iam_policy.upstream-v3.6.3.json")).Statement :
        s.Effect == u.Effect &&
        jsonencode(s.Resource) == jsonencode(u.Resource) &&
        jsonencode(try(s.Condition, "none")) == jsonencode(try(u.Condition, "none")) &&
        length(setsubtract(toset(flatten([s.Action])), toset(flatten([u.Action])))) == 0
      ])
    ])
    error_message = "A statement was widened or altered compared with the upstream policy."
  }
}

run "required_actions_kept" {
  command = plan

  assert {
    condition = length(setsubtract(
      toset([
        "ec2:DescribeSecurityGroups",
        "ec2:DescribeSubnets",
        "acm:ListCertificates",
        "acm:DescribeCertificate",
        "elasticloadbalancing:CreateLoadBalancer",
        "elasticloadbalancing:CreateTargetGroup",
        "elasticloadbalancing:CreateListener",
        "elasticloadbalancing:SetSecurityGroups",
        "elasticloadbalancing:RegisterTargets",
        "elasticloadbalancing:DeregisterTargets",
        "elasticloadbalancing:AddTags",
        "elasticloadbalancing:DeleteLoadBalancer",
        "elasticloadbalancing:DeleteTargetGroup",
      ]),
      toset(flatten([for s in jsondecode(aws_iam_policy.this.policy).Statement : flatten([s.Action])]))
    )) == 0
    error_message = "Actions needed to create, serve and delete the ALB are missing."
  }
}

run "helm_values_match_the_policy" {
  command = plan

  assert {
    condition = alltrue([
      for key in ["enableBackendSecurityGroup", "enableShield", "enableWaf", "enableWafv2"] :
      yamldecode(file("${path.module}/../../../k8s/platform/aws-load-balancer-controller/values.yaml"))[key] == false
    ])
    error_message = "values.yaml must disable the backend security group, Shield, WAF and WAFv2."
  }
}
