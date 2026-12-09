# IRSA role of External Secrets Operator (PETPLAT-37).
# Spec: docs/technical-spec.md#irsa-roles. Decisions: ADR-0017.
#
# The role is assumed with a token of the service account external-secrets-sa, which the
# ClusterSecretStore references. The operator itself is installed by scripts/install-eso.sh.
#
# No kms:Decrypt: all secrets use the AWS managed key aws/secretsmanager, whose key policy already
# allows decryption through Secrets Manager. Add it only if a customer managed key is introduced.

locals {
  name_prefix = "${var.project}-${var.environment}"

  # Must match k8s/base/external-secrets/service-account.yaml.
  namespace            = "external-secrets"
  service_account_name = "external-secrets-sa"

  # Mandatory tags always win over caller-supplied tags.
  common_tags = merge(var.tags, {
    Project     = var.project
    Environment = var.environment
    ManagedBy   = "terraform"
  })
}

# Trust policy built with jsonencode so tests can assert the service account and audience.
resource "aws_iam_role" "this" {
  name = "${local.name_prefix}-eso-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid    = "ESOAssumeRoleWithWebIdentity"
      Effect = "Allow"
      Principal = {
        Federated = var.oidc_provider_arn
      }
      Action = "sts:AssumeRoleWithWebIdentity"
      Condition = {
        StringEquals = {
          "${var.oidc_provider_url}:sub" = "system:serviceaccount:${local.namespace}:${local.service_account_name}"
          "${var.oidc_provider_url}:aud" = "sts.amazonaws.com"
        }
      }
    }]
  })

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-eso-role"
  })
}

resource "aws_iam_role_policy" "secrets_read" {
  name = "${local.name_prefix}-eso-secrets-read"
  role = aws_iam_role.this.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid    = "ReadEnvironmentSecrets"
      Effect = "Allow"
      Action = [
        "secretsmanager:GetSecretValue",
        "secretsmanager:DescribeSecret",
      ]
      Resource = var.secret_arns
    }]
  })
}
