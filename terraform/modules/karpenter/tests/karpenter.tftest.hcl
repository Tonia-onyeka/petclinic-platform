# Tests for the karpenter module (PETPLAT-73).
# Run from terraform/modules/karpenter:
#   terraform init -backend=false
#   terraform test
# Plan-only: the provider skips credential and account checks, so no AWS API is called.
# The account ID and names below are fixtures.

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
  cluster_name      = "petclinic-dev"
  oidc_provider_arn = "arn:aws:iam::123456789012:oidc-provider/oidc.eks.eu-central-1.amazonaws.com/id/TEST"
  oidc_provider_url = "oidc.eks.eu-central-1.amazonaws.com/id/TEST"
  node_role_arn     = "arn:aws:iam::123456789012:role/petclinic-dev-eks-node-role"
  node_role_name    = "petclinic-dev-eks-node-role"
}

run "trust_is_limited_to_the_karpenter_service_account" {
  command = plan

  assert {
    condition     = jsondecode(aws_iam_role.controller.assume_role_policy).Statement[0].Condition.StringEquals["oidc.eks.eu-central-1.amazonaws.com/id/TEST:sub"] == "system:serviceaccount:kube-system:karpenter"
    error_message = "Only the kube-system/karpenter service account may assume the role."
  }

  assert {
    condition     = jsondecode(aws_iam_role.controller.assume_role_policy).Statement[0].Condition.StringEquals["oidc.eks.eu-central-1.amazonaws.com/id/TEST:aud"] == "sts.amazonaws.com"
    error_message = "The audience must be sts.amazonaws.com."
  }
}

run "no_wildcard_actions_or_instance_profile_writes" {
  command = plan

  assert {
    condition = alltrue([
      for a in flatten([for p in aws_iam_policy.controller : [for s in jsondecode(p.policy).Statement : flatten([s.Action])]]) :
      !strcontains(a, "*")
    ])
    error_message = "No action may contain a wildcard."
  }

  assert {
    condition = length(setintersection(
      toset(flatten([for p in aws_iam_policy.controller : [for s in jsondecode(p.policy).Statement : flatten([s.Action])]])),
      toset([
        "iam:CreateInstanceProfile", "iam:TagInstanceProfile", "iam:DeleteInstanceProfile",
        "iam:AddRoleToInstanceProfile", "iam:RemoveRoleFromInstanceProfile",
        "iam:CreateRole", "iam:AttachRolePolicy",
      ])
    )) == 0
    error_message = "The controller must not be able to create or change roles or instance profiles."
  }
}

run "write_statements_are_scoped" {
  command = plan

  # Statements on Resource "*" may only read.
  assert {
    condition = alltrue([
      for s in flatten([for p in aws_iam_policy.controller : jsondecode(p.policy).Statement]) :
      alltrue([for a in flatten([s.Action]) : can(regex("^[a-z0-9-]+:(Describe|Get|List)", a))])
      if contains(flatten([s.Resource]), "*")
    ])
    error_message = "Only read actions may use Resource \"*\"."
  }

  assert {
    condition = alltrue([
      for s in jsondecode(aws_iam_policy.controller["node-lifecycle"].policy).Statement :
      s.Condition.StringEquals["aws:ResourceTag/kubernetes.io/cluster/petclinic-dev"] == "owned"
      if s.Sid == "AllowScopedDeletion"
    ])
    error_message = "Termination must be limited to instances tagged as owned by this cluster."
  }

  assert {
    condition = (
      jsondecode(aws_iam_policy.controller["iam-integration"].policy).Statement[0].Resource == "arn:aws:iam::123456789012:role/petclinic-dev-eks-node-role" &&
      contains(jsondecode(aws_iam_policy.controller["iam-integration"].policy).Statement[0].Condition.StringEquals["iam:PassedToService"], "ec2.amazonaws.com")
    )
    error_message = "PassRole must be limited to the node role, passed to EC2."
  }

  assert {
    condition     = jsondecode(aws_iam_policy.controller["cluster-and-queue"].policy).Statement[1].Resource == "arn:aws:sqs:eu-central-1:123456789012:petclinic-dev-karpenter"
    error_message = "Queue permissions must be limited to the interruption queue."
  }
}

run "policies_fit_the_iam_size_limit" {
  command = plan

  assert {
    condition     = alltrue([for p in aws_iam_policy.controller : length(p.policy) <= 6144])
    error_message = "A managed policy exceeds 6144 characters."
  }

  assert {
    condition     = length(aws_iam_role_policy_attachment.controller) == 4
    error_message = "All four policies must be attached."
  }
}

run "node_profile_queue_and_rules" {
  command = plan

  assert {
    condition = (
      aws_iam_instance_profile.node.name == "petclinic-dev-karpenter-node-profile" &&
      aws_iam_instance_profile.node.role == "petclinic-dev-eks-node-role"
    )
    error_message = "The instance profile must wrap the existing node role."
  }

  assert {
    condition = (
      aws_sqs_queue.interruption.name == "petclinic-dev-karpenter" &&
      aws_sqs_queue.interruption.sqs_managed_sse_enabled &&
      aws_sqs_queue.interruption.message_retention_seconds == 300
    )
    error_message = "The queue must be encrypted and keep messages for 5 minutes."
  }

  assert {
    condition = toset([for r in aws_cloudwatch_event_rule.interruption : jsondecode(r.event_pattern)["detail-type"][0]]) == toset([
      "EC2 Spot Instance Interruption Warning",
      "EC2 Instance Rebalance Recommendation",
      "EC2 Instance State-change Notification",
      "AWS Health Event",
    ])
    error_message = "The four PETPLAT-73 event types must be covered."
  }

  assert {
    condition     = length(aws_cloudwatch_event_target.interruption) == 4
    error_message = "Every rule needs a target."
  }

  assert {
    condition = alltrue([
      for tags in concat(
        [aws_iam_role.controller.tags, aws_iam_instance_profile.node.tags, aws_sqs_queue.interruption.tags],
        [for r in aws_cloudwatch_event_rule.interruption : r.tags],
        [for p in aws_iam_policy.controller : p.tags],
      ) : tags["Project"] == "petclinic" && tags["Environment"] == "dev" && tags["ManagedBy"] == "terraform"
    ])
    error_message = "Every taggable resource must carry the mandatory tags."
  }

  assert {
    condition     = output.karpenter_version == "1.14.5"
    error_message = "The pinned version must be 1.14.5."
  }
}

run "spot_permissions_are_in_the_controller_policies" {
  command = plan

  # PETPLAT-74: Spot needs no new controller permission. Launching Spot instances is covered by the
  # tagged RunInstances and CreateFleet statement (it lists spot-instances-request), and prices come
  # from DescribeSpotPriceHistory.
  assert {
    condition = anytrue([
      for s in jsondecode(aws_iam_policy.controller["node-lifecycle"].policy).Statement :
      contains(try(tolist(s.Action), [s.Action]), "ec2:CreateFleet") &&
      anytrue([for r in try(tolist(s.Resource), [s.Resource]) : endswith(r, ":*:spot-instances-request/*")])
    ])
    error_message = "The controller must be allowed to create spot-instances-request resources."
  }

  assert {
    condition = anytrue([
      for s in jsondecode(aws_iam_policy.controller["resource-discovery"].policy).Statement :
      contains(try(tolist(s.Action), [s.Action]), "ec2:DescribeSpotPriceHistory")
    ])
    error_message = "The controller must be allowed to read Spot prices."
  }

  assert {
    condition = !anytrue(flatten([
      for p in aws_iam_policy.controller : [
        for s in jsondecode(p.policy).Statement : contains(try(tolist(s.Action), [s.Action]), "iam:CreateServiceLinkedRole")
      ]
    ]))
    error_message = "The controller role must not be able to create service-linked roles."
  }
}

run "spot_service_linked_role_is_off_by_default" {
  command = plan

  assert {
    condition     = length(aws_iam_service_linked_role.spot) == 0 && output.spot_service_linked_role_arn == null
    error_message = "Nothing may be created for the Spot service-linked role unless it is asked for."
  }
}

run "spot_service_linked_role_when_requested" {
  command = plan

  variables {
    create_spot_service_linked_role = true
  }

  assert {
    condition = (
      length(aws_iam_service_linked_role.spot) == 1 &&
      aws_iam_service_linked_role.spot[0].aws_service_name == "spot.amazonaws.com" &&
      aws_iam_service_linked_role.spot[0].tags["Project"] == "petclinic" &&
      aws_iam_service_linked_role.spot[0].tags["ManagedBy"] == "terraform"
    )
    error_message = "Exactly one Spot service-linked role, with the mandatory tags, must be planned."
  }
}

run "unknown_environment_rejected" {
  command = plan

  variables {
    environment = "test"
  }

  expect_failures = [var.environment]
}

run "non_role_arn_rejected" {
  command = plan

  variables {
    node_role_arn = "petclinic-dev-eks-node-role"
  }

  expect_failures = [var.node_role_arn]
}
