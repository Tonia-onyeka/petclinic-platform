# Managed node group tests for the eks module (PETPLAT-13, ADR-0012/0013/0014).
# Run from terraform/modules/eks:
#   terraform init -backend=false
#   terraform test
# Plan-only: the provider skips credential and account checks, so no AWS API is called.
# All values below are test fixtures (documentation-range CIDR, fake IDs, dummy credentials).
#
# Plan-only tests cannot see computed values (role ARN wiring, launch template version) or
# lifecycle behaviour (create_before_destroy, rolling replacement); those are covered by plan
# review and by the dev deployment checks (PETPLAT-16).

provider "aws" {
  region                      = "eu-central-1"
  access_key                  = "test"
  secret_key                  = "test"
  skip_credentials_validation = true
  skip_requesting_account_id  = true
  skip_metadata_api_check     = true
}

variables {
  environment   = "dev"
  subnet_ids    = ["subnet-0123456789abcdef0", "subnet-0fedcba9876543210"]
  cluster_sg_id = "sg-0123456789abcdef0"
  node_sg_id    = "sg-0fedcba9876543210"
  # Fixture only, not a real add-on version: the EBS CSI version has no default (see variables.tf).
  addon_versions = {
    aws_ebs_csi_driver = "v1.99.0-eksbuild.1"
  }

  access_entries = {
    admin = { principal_arn = "arn:aws:iam::123456789012:role/test-admin" }
  }
  public_access_cidrs = ["192.0.2.0/24"]
}

# --- node group ------------------------------------------------------------------------

run "node_group_defaults" {
  command = plan

  assert {
    condition = (
      aws_eks_node_group.this.node_group_name == "petclinic-dev-nodes" &&
      aws_eks_node_group.this.cluster_name == "petclinic-dev" &&
      aws_eks_node_group.this.ami_type == "AL2023_ARM_64_STANDARD" &&
      aws_eks_node_group.this.capacity_type == "ON_DEMAND" &&
      aws_eks_node_group.this.instance_types == tolist(["t4g.small"])
    )
    error_message = "Node group must be petclinic-dev-nodes: ON_DEMAND t4g.small with AL2023_ARM_64_STANDARD."
  }

  assert {
    condition = (
      aws_eks_node_group.this.scaling_config[0].min_size == 2 &&
      aws_eks_node_group.this.scaling_config[0].max_size == 4 &&
      aws_eks_node_group.this.scaling_config[0].desired_size == 2
    )
    error_message = "Default scaling must be min 2, max 4, desired 2."
  }

  assert {
    condition     = aws_eks_node_group.this.subnet_ids == toset(["subnet-0123456789abcdef0", "subnet-0fedcba9876543210"])
    error_message = "Nodes must launch in the subnets passed in subnet_ids (public subnets)."
  }

  assert {
    condition     = aws_eks_node_group.this.update_config[0].max_unavailable == 1
    error_message = "Rolling updates must replace one node at a time."
  }

  assert {
    condition     = length(aws_eks_node_group.this.taint) == 0
    error_message = "No taints by default."
  }
}

run "node_group_prod_name" {
  command = plan

  variables {
    environment = "prod"
  }

  assert {
    condition     = aws_eks_node_group.this.node_group_name == "petclinic-prod-nodes" && aws_iam_role.node.name == "petclinic-prod-eks-node-role"
    error_message = "Prod names must be petclinic-prod-nodes and petclinic-prod-eks-node-role."
  }
}

run "node_group_uses_launch_template" {
  command = plan

  assert {
    condition     = length(aws_eks_node_group.this.launch_template) == 1
    error_message = "The node group must reference the launch template (ADR-0012)."
  }
}

# Mandatory labels win over caller labels; other caller labels are kept.
run "node_labels" {
  command = plan

  assert {
    condition     = aws_eks_node_group.this.labels == tomap({ environment = "dev", "managed-by" = "terraform" })
    error_message = "Labels must be exactly environment and managed-by by default."
  }
}

run "mandatory_labels_win" {
  command = plan

  variables {
    node_labels = {
      environment = "not-dev"
      role        = "app"
    }
  }

  assert {
    condition = (
      aws_eks_node_group.this.labels["environment"] == "dev" &&
      aws_eks_node_group.this.labels["managed-by"] == "terraform" &&
      aws_eks_node_group.this.labels["role"] == "app"
    )
    error_message = "Mandatory labels must win; extra labels must be kept."
  }
}

run "taints_supported" {
  command = plan

  variables {
    node_taints = [
      { key = "dedicated", value = "app", effect = "NO_SCHEDULE" },
    ]
  }

  assert {
    condition     = [for t in aws_eks_node_group.this.taint : "${t.key}=${t.value}:${t.effect}"] == ["dedicated=app:NO_SCHEDULE"]
    error_message = "A configured taint must reach the node group with its key, value and effect unchanged."
  }
}

# A taint without a value is passed with the value unset, not as an empty string.
run "taint_without_value" {
  command = plan

  variables {
    node_taints = [
      { key = "dedicated", effect = "NO_EXECUTE" },
    ]
  }

  assert {
    condition     = [for t in aws_eks_node_group.this.taint : t.key] == ["dedicated"] && [for t in aws_eks_node_group.this.taint : t.effect] == ["NO_EXECUTE"] && [for t in aws_eks_node_group.this.taint : t.value == null || t.value == ""] == [true]
    error_message = "A taint without a value must keep its key and effect."
  }
}

run "mandatory_tags_on_node_resources" {
  command = plan

  variables {
    tags = {
      Environment = "not-dev"
      Team        = "platform"
    }
  }

  assert {
    condition = (
      aws_eks_node_group.this.tags["Environment"] == "dev" &&
      aws_eks_node_group.this.tags["Project"] == "petclinic" &&
      aws_eks_node_group.this.tags["ManagedBy"] == "terraform" &&
      aws_eks_node_group.this.tags["Team"] == "platform" &&
      aws_iam_role.node.tags["Environment"] == "dev" &&
      aws_launch_template.node.tags["Environment"] == "dev"
    )
    error_message = "Node group, node role and launch template must carry the mandatory tags (mandatory values win)."
  }
}

# --- node IAM role ---------------------------------------------------------------------

run "node_role" {
  command = plan

  assert {
    condition     = aws_iam_role.node.name == "petclinic-dev-eks-node-role"
    error_message = "Node role must be named petclinic-dev-eks-node-role."
  }

  assert {
    condition = (
      length(jsondecode(data.aws_iam_policy_document.node_assume_role.json).Statement) == 1 &&
      jsondecode(data.aws_iam_policy_document.node_assume_role.json).Statement[0].Effect == "Allow" &&
      jsondecode(data.aws_iam_policy_document.node_assume_role.json).Statement[0].Action == "sts:AssumeRole" &&
      jsondecode(data.aws_iam_policy_document.node_assume_role.json).Statement[0].Principal.Service == "ec2.amazonaws.com"
    )
    error_message = "Node role trust policy must be a single Allow of sts:AssumeRole to ec2.amazonaws.com."
  }

  assert {
    condition = (
      toset(keys(aws_iam_role_policy_attachment.node)) == toset([
        "arn:aws:iam::aws:policy/AmazonEKSWorkerNodePolicy",
        "arn:aws:iam::aws:policy/AmazonEKS_CNI_Policy",
        "arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryReadOnly",
      ])
    )
    error_message = "Node role must have exactly AmazonEKSWorkerNodePolicy, AmazonEKS_CNI_Policy and AmazonEC2ContainerRegistryReadOnly attached."
  }
}

# --- launch template (ADR-0012, ADR-0014) ---------------------------------------------

run "launch_template_node_sg" {
  command = plan

  assert {
    condition     = aws_launch_template.node.vpc_security_group_ids == toset(["sg-0fedcba9876543210"])
    error_message = "The launch template must attach the Terraform node SG and nothing else (ADR-0012)."
  }

  assert {
    condition     = aws_launch_template.node.image_id == null && aws_launch_template.node.instance_type == null
    error_message = "The launch template must not set image_id or instance_type; the node group's ami_type and instance_types decide them."
  }
}

run "launch_template_imds" {
  command = plan

  assert {
    condition = (
      aws_launch_template.node.metadata_options[0].http_endpoint == "enabled" &&
      aws_launch_template.node.metadata_options[0].http_tokens == "required" &&
      aws_launch_template.node.metadata_options[0].http_put_response_hop_limit == 1
    )
    error_message = "IMDSv2 must be required with hop limit 1 by default."
  }
}

run "imds_hop_limit_two_accepted" {
  command = plan

  variables {
    node_imds_hop_limit = 2
  }

  assert {
    condition     = aws_launch_template.node.metadata_options[0].http_put_response_hop_limit == 2 && aws_launch_template.node.metadata_options[0].http_tokens == "required"
    error_message = "Hop limit 2 is the approved fallback and must keep IMDSv2 required."
  }
}

run "launch_template_root_volume" {
  command = plan

  assert {
    condition = (
      length(aws_launch_template.node.block_device_mappings) == 1 &&
      aws_launch_template.node.block_device_mappings[0].device_name == "/dev/xvda" &&
      aws_launch_template.node.block_device_mappings[0].ebs[0].volume_size == 20 &&
      aws_launch_template.node.block_device_mappings[0].ebs[0].volume_type == "gp3" &&
      aws_launch_template.node.block_device_mappings[0].ebs[0].encrypted == "true" &&
      aws_launch_template.node.block_device_mappings[0].ebs[0].delete_on_termination == "true"
    )
    error_message = "Root volume must be /dev/xvda, 20 GB, gp3, encrypted, deleted on termination."
  }
}

run "disk_size_boundaries_accepted" {
  command = plan

  variables {
    node_disk_size = 100
  }

  assert {
    condition     = aws_launch_template.node.block_device_mappings[0].ebs[0].volume_size == 100
    error_message = "100 GB (the upper bound) must be accepted."
  }
}

run "disk_size_configurable" {
  command = plan

  variables {
    node_disk_size = 30
  }

  assert {
    condition     = aws_launch_template.node.block_device_mappings[0].ebs[0].volume_size == 30
    error_message = "node_disk_size must set the root volume size."
  }
}

run "launch_template_tag_specifications" {
  command = plan

  assert {
    condition = (
      length(aws_launch_template.node.tag_specifications) == 2 &&
      toset([for t in aws_launch_template.node.tag_specifications : t.resource_type]) == toset(["instance", "volume"]) &&
      alltrue([
        for t in aws_launch_template.node.tag_specifications :
        t.tags["Project"] == "petclinic" && t.tags["Environment"] == "dev" && t.tags["ManagedBy"] == "terraform"
      ])
    )
    error_message = "Instances and volumes must be tagged with Project, Environment and ManagedBy through tag_specifications."
  }
}

# --- input validation ------------------------------------------------------------------

run "x86_instance_type_rejected" {
  command = plan

  variables {
    node_instance_types = ["t3.small"]
  }

  expect_failures = [var.node_instance_types]
}

run "gpu_x86_instance_type_rejected" {
  command = plan

  variables {
    node_instance_types = ["g4dn.xlarge"]
  }

  expect_failures = [var.node_instance_types]
}

run "empty_instance_types_rejected" {
  command = plan

  variables {
    node_instance_types = []
  }

  expect_failures = [var.node_instance_types]
}

run "other_graviton_types_accepted" {
  command = plan

  variables {
    node_instance_types = ["m7g.large", "c6gd.xlarge"]
  }

  assert {
    condition     = length(aws_eks_node_group.this.instance_types) == 2
    error_message = "Graviton families other than t4g must be accepted."
  }
}

run "al2_ami_type_rejected" {
  command = plan

  variables {
    node_ami_type = "AL2_ARM_64"
  }

  expect_failures = [var.node_ami_type]
}

run "x86_ami_type_rejected" {
  command = plan

  variables {
    node_ami_type = "AL2023_x86_64_STANDARD"
  }

  expect_failures = [var.node_ami_type]
}

run "hop_limit_three_rejected" {
  command = plan

  variables {
    node_imds_hop_limit = 3
  }

  expect_failures = [var.node_imds_hop_limit]
}

run "hop_limit_zero_rejected" {
  command = plan

  variables {
    node_imds_hop_limit = 0
  }

  expect_failures = [var.node_imds_hop_limit]
}

run "disk_below_ami_minimum_rejected" {
  command = plan

  variables {
    node_disk_size = 10
  }

  expect_failures = [var.node_disk_size]
}

run "disk_above_cost_guard_rejected" {
  command = plan

  variables {
    node_disk_size = 500
  }

  expect_failures = [var.node_disk_size]
}

run "invalid_node_sg_rejected" {
  command = plan

  variables {
    node_sg_id = "not-a-security-group"
  }

  expect_failures = [var.node_sg_id]
}

run "invalid_taint_effect_rejected" {
  command = plan

  variables {
    node_taints = [
      { key = "dedicated", effect = "NoSchedule" },
    ]
  }

  expect_failures = [var.node_taints]
}

run "zero_sizes_rejected" {
  command = plan

  variables {
    node_min_size = 0
  }

  expect_failures = [var.node_min_size]
}

# Cross-variable ordering is enforced by a precondition on the node group.
run "min_above_desired_rejected" {
  command = plan

  variables {
    node_min_size     = 3
    node_desired_size = 2
    node_max_size     = 4
  }

  expect_failures = [aws_eks_node_group.this]
}

run "desired_above_max_rejected" {
  command = plan

  variables {
    node_min_size     = 2
    node_desired_size = 5
    node_max_size     = 4
  }

  expect_failures = [aws_eks_node_group.this]
}

run "custom_valid_sizes_accepted" {
  command = plan

  variables {
    node_min_size     = 1
    node_desired_size = 3
    node_max_size     = 6
  }

  assert {
    condition = (
      aws_eks_node_group.this.scaling_config[0].min_size == 1 &&
      aws_eks_node_group.this.scaling_config[0].desired_size == 3 &&
      aws_eks_node_group.this.scaling_config[0].max_size == 6
    )
    error_message = "Custom sizes within min <= desired <= max must be accepted."
  }
}

# Boundaries of the ordering rule: equality is allowed on both sides.
run "min_equals_desired_equals_max_accepted" {
  command = plan

  variables {
    node_min_size     = 2
    node_desired_size = 2
    node_max_size     = 2
  }

  assert {
    condition     = aws_eks_node_group.this.scaling_config[0].max_size == 2
    error_message = "min == desired == max must be accepted."
  }
}

run "desired_equals_max_accepted" {
  command = plan

  variables {
    node_min_size     = 2
    node_desired_size = 4
    node_max_size     = 4
  }

  assert {
    condition     = aws_eks_node_group.this.scaling_config[0].desired_size == 4
    error_message = "desired == max must be accepted."
  }
}

run "min_equals_desired_accepted" {
  command = plan

  variables {
    node_min_size     = 3
    node_desired_size = 3
    node_max_size     = 4
  }

  assert {
    condition     = aws_eks_node_group.this.scaling_config[0].min_size == 3
    error_message = "min == desired must be accepted."
  }
}
