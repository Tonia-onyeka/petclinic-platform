# IAM policy and IRSA role for the AWS Load Balancer Controller (PETPLAT-29).
# Spec: docs/technical-spec.md#irsa-roles. Decisions: ADR-0016.
#
# The controller itself is installed with Helm by scripts/install-lb-controller.sh.
#
# iam_policy.json is the official policy of controller v3.6.3 with write permissions removed
# (ADR-0016): all EC2 security group writes and security group tagging, and all WAF and Shield
# changes. Nothing is added or reworded. The unmodified original is kept for comparison:
#   iam_policy.upstream-v3.6.3.json, from
#   https://raw.githubusercontent.com/kubernetes-sigs/aws-load-balancer-controller/v3.6.3/docs/install/iam_policy.json
#
# The removal relies on settings that must stay as they are:
#   - every Ingress sets alb.ingress.kubernetes.io/security-groups and leaves
#     manage-backend-security-group-rules "false" (ADR-0012), and requests no WAF or Shield;
#   - the Helm values disable the backend security group, WAF, WAFv2 and Shield.
# Without them the controller gets AccessDenied. Services of type LoadBalancer are not supported.
#
# Update both JSON files only together with the version pinned in the install script, and apply
# the same removals. The remaining statements still contain Resource "*" and conditions that test
# only whether the cluster tag exists: a proposed exception to the least-privilege rule (ADR-0016).

locals {
  name_prefix = "${var.project}-${var.environment}"

  # Must match serviceAccount.name and the namespace used by the Helm release.
  namespace            = "kube-system"
  service_account_name = "aws-load-balancer-controller"

  # Mandatory tags always win over caller-supplied tags.
  common_tags = merge(var.tags, {
    Project     = var.project
    Environment = var.environment
    ManagedBy   = "terraform"
  })
}

resource "aws_iam_policy" "this" {
  name        = "${local.name_prefix}-lb-controller-policy"
  description = "AWS Load Balancer Controller v3.6.3 permissions without security group, WAF and Shield writes."
  policy      = jsonencode(jsondecode(file("${path.module}/iam_policy.json")))

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-lb-controller-policy"
  })
}

# Trust policy built with jsonencode so tests can assert the service account and audience.
resource "aws_iam_role" "this" {
  name = "${local.name_prefix}-lb-controller-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid    = "LBControllerAssumeRoleWithWebIdentity"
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
    Name = "${local.name_prefix}-lb-controller-role"
  })
}

resource "aws_iam_role_policy_attachment" "this" {
  role       = aws_iam_role.this.name
  policy_arn = aws_iam_policy.this.arn
}
