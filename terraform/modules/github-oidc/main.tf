# GitHub Actions OIDC federation for CI image pushes (PETPLAT-52).
# Spec: docs/technical-spec.md#cicd-pipeline. Guide: docs/github-actions-oidc.md.
#
# GitHub Actions in the application repository exchange a short-lived OIDC token for this role, so
# no long-lived AWS access key exists. The role can only push images to the given ECR repositories.
#
# The IAM OIDC provider for token.actions.githubusercontent.com is account-wide: AWS allows one per
# account. By default this module creates it; pass oidc_provider_arn to reuse an existing one.
# Dev owns it, so a Prod role must reference the provider by ARN instead of creating a second one.
#
# Least-privilege exception: ecr:GetAuthorizationToken does not support resource-level permissions,
# so it is allowed on Resource "*". It only returns a registry login token. Every action that can
# change an image is limited to the exact repository ARNs.

locals {
  name_prefix = "${var.project}-${var.environment}"

  # Role name fixed by the spec (technical-spec.md#oidc-federation-no-long-lived-credentials).
  role_name = "${var.project}-github-actions-role"

  # Issuer host as used in the :aud and :sub condition keys.
  oidc_host = "token.actions.githubusercontent.com"

  # Exact subject: pushes to one branch of one repository. No wildcard is ever built.
  subject = coalesce(var.github_subject, "repo:${var.github_repository}:ref:refs/heads/${var.github_branch}")

  create_provider = var.oidc_provider_arn == null
  provider_arn    = local.create_provider ? aws_iam_openid_connect_provider.github[0].arn : var.oidc_provider_arn

  # Mandatory tags always win over caller-supplied tags.
  common_tags = merge(var.tags, {
    Project     = var.project
    Environment = var.environment
    ManagedBy   = "terraform"
  })
}

# No thumbprint_list: AWS provider 5.x allows omitting it and IAM validates the issuer against its
# trusted certificate authorities (same as the EKS cluster provider).
resource "aws_iam_openid_connect_provider" "github" {
  count = local.create_provider ? 1 : 0

  url            = "https://${local.oidc_host}"
  client_id_list = ["sts.amazonaws.com"]

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-github-oidc"
  })
}

# Trust policy built with jsonencode so tests can assert the audience and subject.
resource "aws_iam_role" "this" {
  name = local.role_name

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid    = "GitHubActionsAssumeRoleWithWebIdentity"
      Effect = "Allow"
      Principal = {
        Federated = local.provider_arn
      }
      Action = "sts:AssumeRoleWithWebIdentity"
      Condition = {
        StringEquals = {
          "${local.oidc_host}:aud" = "sts.amazonaws.com"
          "${local.oidc_host}:sub" = local.subject
        }
      }
    }]
  })

  tags = merge(local.common_tags, {
    Name = local.role_name
  })
}

resource "aws_iam_role_policy" "ecr_push" {
  name = "${local.role_name}-ecr-push"
  role = aws_iam_role.this.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        # No resource-level permissions exist for this action (documented exception, see header).
        Sid      = "EcrRegistryLogin"
        Effect   = "Allow"
        Action   = ["ecr:GetAuthorizationToken"]
        Resource = "*"
      },
      {
        Sid    = "EcrPushToServiceRepositories"
        Effect = "Allow"
        Action = [
          "ecr:BatchCheckLayerAvailability",
          "ecr:InitiateLayerUpload",
          "ecr:UploadLayerPart",
          "ecr:CompleteLayerUpload",
          "ecr:PutImage",
          # Added by hand in AWS on 2026-12-08 and reconciled here. Scoped to the same repositories.
          # Not confirmed to be needed: the build workflow only runs `docker push`.
          "ecr:BatchGetImage",
        ]
        Resource = var.ecr_repository_arns
      },
    ]
  })
}
