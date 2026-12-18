# AWS resources Karpenter needs (PETPLAT-73): controller IRSA role and policies, an instance
# profile for the nodes it launches, the interruption queue and the EventBridge rules feeding it.
# Spec: docs/technical-spec.md#karpenter-node-autoscaling. Decisions: ADR-0018.
#
# Not here: the Helm charts and the NodePool and EC2NodeClass manifests. They are Kubernetes
# objects and are installed separately (ADR-0018).
#
# Reused, not created: the cluster's OIDC provider, the managed node group's IAM role (with the
# EKS access entry it already has) and the node security group.
#
# The policy statements are those of the upstream CloudFormation template for the pinned version:
#   https://raw.githubusercontent.com/aws/karpenter-provider-aws/v1.14.5/website/content/en/preview/getting-started/getting-started-with-karpenter/cloudformation.yaml
# Left out: creating, tagging, changing and deleting instance profiles (the profile is created here
# and set in EC2NodeClass spec.instanceProfile) and the zonal shift policy (feature not enabled).
# Change the version and these statements together.

locals {
  name_prefix = "${var.project}-${var.environment}"

  karpenter_version = "1.14.5"

  # Must match serviceAccount.name and the namespace of the Helm release.
  namespace            = "kube-system"
  service_account_name = "karpenter"

  # Partition and account come from the node role ARN, and the queue ARN is built from its name, so
  # that the policies are fully known (reviewable and testable) at plan time.
  partition  = split(":", var.node_role_arn)[1]
  account_id = split(":", var.node_role_arn)[4]
  queue_name = "${local.name_prefix}-karpenter"
  queue_arn  = "arn:${local.partition}:sqs:${var.region}:${local.account_id}:${local.queue_name}"
  ec2_arn    = "arn:${local.partition}:ec2:${var.region}"

  # Tags Karpenter puts on what it creates; the write permissions are conditional on them.
  cluster_tag = "kubernetes.io/cluster/${var.cluster_name}"

  created_resource_arns = [
    for r in ["fleet", "instance", "volume", "network-interface", "launch-template", "spot-instances-request"] :
    "${local.ec2_arn}:*:${r}/*"
  ]

  interruption_events = {
    spot-interruption     = { source = "aws.ec2", detail_type = "EC2 Spot Instance Interruption Warning" }
    rebalance             = { source = "aws.ec2", detail_type = "EC2 Instance Rebalance Recommendation" }
    instance-state-change = { source = "aws.ec2", detail_type = "EC2 Instance State-change Notification" }
    health-event          = { source = "aws.health", detail_type = "AWS Health Event" }
  }

  # Mandatory tags always win over caller-supplied tags.
  common_tags = merge(var.tags, {
    Project     = var.project
    Environment = var.environment
    ManagedBy   = "terraform"
  })

  # Four managed policies, because one would exceed the IAM size limit.
  policies = {
    node-lifecycle = [
      {
        Sid    = "AllowScopedEC2InstanceAccessActions"
        Effect = "Allow"
        Action = ["ec2:RunInstances", "ec2:CreateFleet"]
        Resource = [
          "${local.ec2_arn}::image/*",
          "${local.ec2_arn}::snapshot/*",
          "${local.ec2_arn}:*:security-group/*",
          "${local.ec2_arn}:*:subnet/*",
          "${local.ec2_arn}:*:capacity-reservation/*",
          "${local.ec2_arn}:*:placement-group/*",
        ]
      },
      {
        Sid      = "AllowScopedEC2LaunchTemplateAccessActions"
        Effect   = "Allow"
        Action   = ["ec2:RunInstances", "ec2:CreateFleet"]
        Resource = "${local.ec2_arn}:*:launch-template/*"
        Condition = {
          StringEquals = { "aws:ResourceTag/${local.cluster_tag}" = "owned" }
          StringLike   = { "aws:ResourceTag/karpenter.sh/nodepool" = "*" }
        }
      },
      {
        Sid      = "AllowScopedEC2InstanceActionsWithTags"
        Effect   = "Allow"
        Action   = ["ec2:RunInstances", "ec2:CreateFleet", "ec2:CreateLaunchTemplate"]
        Resource = local.created_resource_arns
        Condition = {
          StringEquals = {
            "aws:RequestTag/${local.cluster_tag}" = "owned"
            "aws:RequestTag/eks:eks-cluster-name" = var.cluster_name
          }
          StringLike = { "aws:RequestTag/karpenter.sh/nodepool" = "*" }
        }
      },
      {
        Sid      = "AllowScopedResourceCreationTagging"
        Effect   = "Allow"
        Action   = "ec2:CreateTags"
        Resource = local.created_resource_arns
        Condition = {
          StringEquals = {
            "aws:RequestTag/${local.cluster_tag}" = "owned"
            "aws:RequestTag/eks:eks-cluster-name" = var.cluster_name
            "ec2:CreateAction"                    = ["RunInstances", "CreateFleet", "CreateLaunchTemplate"]
          }
          StringLike = { "aws:RequestTag/karpenter.sh/nodepool" = "*" }
        }
      },
      {
        Sid      = "AllowScopedResourceTagging"
        Effect   = "Allow"
        Action   = "ec2:CreateTags"
        Resource = "${local.ec2_arn}:*:instance/*"
        Condition = {
          StringEquals                = { "aws:ResourceTag/${local.cluster_tag}" = "owned" }
          StringLike                  = { "aws:ResourceTag/karpenter.sh/nodepool" = "*" }
          StringEqualsIfExists        = { "aws:RequestTag/eks:eks-cluster-name" = var.cluster_name }
          "ForAllValues:StringEquals" = { "aws:TagKeys" = ["eks:eks-cluster-name", "karpenter.sh/nodeclaim", "Name"] }
        }
      },
      {
        Sid      = "AllowScopedDeletion"
        Effect   = "Allow"
        Action   = ["ec2:TerminateInstances", "ec2:DeleteLaunchTemplate"]
        Resource = ["${local.ec2_arn}:*:instance/*", "${local.ec2_arn}:*:launch-template/*"]
        Condition = {
          StringEquals = { "aws:ResourceTag/${local.cluster_tag}" = "owned" }
          StringLike   = { "aws:ResourceTag/karpenter.sh/nodepool" = "*" }
        }
      },
    ]

    iam-integration = [
      {
        Sid      = "AllowPassingInstanceRole"
        Effect   = "Allow"
        Action   = "iam:PassRole"
        Resource = var.node_role_arn
        Condition = {
          StringEquals = { "iam:PassedToService" = ["ec2.amazonaws.com", "ec2.amazonaws.com.cn"] }
        }
      },
    ]

    cluster-and-queue = [
      {
        Sid      = "AllowAPIServerEndpointDiscovery"
        Effect   = "Allow"
        Action   = "eks:DescribeCluster"
        Resource = "arn:${local.partition}:eks:${var.region}:${local.account_id}:cluster/${var.cluster_name}"
      },
      {
        Sid      = "AllowInterruptionQueueActions"
        Effect   = "Allow"
        Action   = ["sqs:DeleteMessage", "sqs:GetQueueUrl", "sqs:ReceiveMessage"]
        Resource = local.queue_arn
      },
    ]

    resource-discovery = [
      {
        Sid    = "AllowRegionalReadActions"
        Effect = "Allow"
        Action = [
          "ec2:DescribeCapacityReservations",
          "ec2:DescribeImages",
          "ec2:DescribeInstances",
          "ec2:DescribeInstanceStatus",
          "ec2:DescribeInstanceTypeOfferings",
          "ec2:DescribeInstanceTypes",
          "ec2:DescribeLaunchTemplates",
          "ec2:DescribePlacementGroups",
          "ec2:DescribeSecurityGroups",
          "ec2:DescribeSpotPriceHistory",
          "ec2:DescribeSubnets",
        ]
        Resource  = "*"
        Condition = { StringEquals = { "aws:RequestedRegion" = var.region } }
      },
      {
        Sid      = "AllowSSMReadActions"
        Effect   = "Allow"
        Action   = "ssm:GetParameter"
        Resource = "arn:${local.partition}:ssm:${var.region}::parameter/aws/service/*"
      },
      {
        Sid      = "AllowPricingReadActions"
        Effect   = "Allow"
        Action   = "pricing:GetProducts"
        Resource = "*"
      },
      {
        Sid      = "AllowUnscopedInstanceProfileListAction"
        Effect   = "Allow"
        Action   = "iam:ListInstanceProfiles"
        Resource = "*"
      },
      {
        Sid      = "AllowInstanceProfileReadActions"
        Effect   = "Allow"
        Action   = "iam:GetInstanceProfile"
        Resource = "arn:${local.partition}:iam::${local.account_id}:instance-profile/*"
      },
    ]
  }
}

# --- controller identity -----------------------------------------------------------------

resource "aws_iam_role" "controller" {
  name = "${local.name_prefix}-karpenter-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid    = "KarpenterAssumeRoleWithWebIdentity"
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
    Name = "${local.name_prefix}-karpenter-role"
  })
}

resource "aws_iam_policy" "controller" {
  for_each = local.policies

  name        = "${local.name_prefix}-karpenter-${each.key}"
  description = "Karpenter ${local.karpenter_version} controller permissions: ${each.key}."

  policy = jsonencode({
    Version   = "2012-10-17"
    Statement = each.value
  })

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-karpenter-${each.key}"
  })
}

resource "aws_iam_role_policy_attachment" "controller" {
  for_each = local.policies

  role       = aws_iam_role.controller.name
  policy_arn = aws_iam_policy.controller[each.key].arn
}

# --- nodes -------------------------------------------------------------------------------

# Around the managed node group's role, so Karpenter nodes join with its existing access entry.
resource "aws_iam_instance_profile" "node" {
  name = "${local.name_prefix}-karpenter-node-profile"
  role = var.node_role_name

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-karpenter-node-profile"
  })
}

# --- interruption handling ---------------------------------------------------------------

resource "aws_sqs_queue" "interruption" {
  name                      = local.queue_name
  message_retention_seconds = 300
  sqs_managed_sse_enabled   = true

  tags = merge(local.common_tags, {
    Name = local.queue_name
  })
}

resource "aws_sqs_queue_policy" "interruption" {
  queue_url = aws_sqs_queue.interruption.id

  policy = jsonencode({
    Version = "2012-10-17"
    Id      = "EC2InterruptionPolicy"
    Statement = [
      {
        Sid       = "AllowEventDelivery"
        Effect    = "Allow"
        Principal = { Service = ["events.amazonaws.com", "sqs.amazonaws.com"] }
        Action    = "sqs:SendMessage"
        Resource  = local.queue_arn
      },
      {
        Sid       = "DenyHTTP"
        Effect    = "Deny"
        Principal = "*"
        Action    = "sqs:*"
        Resource  = local.queue_arn
        Condition = { Bool = { "aws:SecureTransport" = "false" } }
      },
    ]
  })
}

# Account-wide singleton, not per environment: AWS allows one per account. It is created here
# because the controller role has no iam:CreateServiceLinkedRole (ADR-0019). Once created it is
# managed by this state, so destroying the environment or setting the variable back to false plans
# to delete the role for every Spot user in the account, and AWS may refuse while Spot instances
# still use it. To keep the role, run `terraform state rm` on this resource before teardown.
resource "aws_iam_service_linked_role" "spot" {
  count = var.create_spot_service_linked_role ? 1 : 0

  aws_service_name = "spot.amazonaws.com"
  description      = "Service-linked role for EC2 Spot instances (Karpenter, PETPLAT-74)."

  tags = merge(local.common_tags, {
    Name = "AWSServiceRoleForEC2Spot"
  })
}

resource "aws_cloudwatch_event_rule" "interruption" {
  for_each = local.interruption_events

  name        = "${local.name_prefix}-karpenter-${each.key}"
  description = "Karpenter interruption handling: ${each.value.detail_type}."

  event_pattern = jsonencode({
    source      = [each.value.source]
    detail-type = [each.value.detail_type]
  })

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-karpenter-${each.key}"
  })
}

resource "aws_cloudwatch_event_target" "interruption" {
  for_each = local.interruption_events

  rule      = aws_cloudwatch_event_rule.interruption[each.key].name
  target_id = "karpenter-interruption-queue"
  arn       = aws_sqs_queue.interruption.arn
}
