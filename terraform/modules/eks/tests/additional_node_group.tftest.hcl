# Optional additional managed node group tests for the eks module (blue-green instance type change).
# Run from terraform/modules/eks:
#   terraform init -backend=false
#   terraform test
# Plan-only: no AWS API is called. All values are test fixtures.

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
  addon_versions = {
    aws_ebs_csi_driver = "v1.99.0-eksbuild.1"
  }
  access_entries = {
    admin = { principal_arn = "arn:aws:iam::123456789012:role/test-admin" }
  }
  public_access_cidrs = ["192.0.2.0/24"]
}

run "additional_group_disabled_by_default" {
  command = plan

  assert {
    condition     = length(aws_eks_node_group.additional) == 0 && output.additional_node_group_name == null
    error_message = "No additional node group may exist unless additional_node_group is set."
  }
}

run "additional_group_enabled_leaves_primary_unchanged" {
  command = plan

  variables {
    additional_node_group = {
      name_suffix    = "medium"
      instance_types = ["t4g.medium"]
      min_size       = 3
      max_size       = 3
      desired_size   = 3
    }
  }

  assert {
    condition = (
      length(aws_eks_node_group.additional) == 1 &&
      aws_eks_node_group.additional[0].node_group_name == "petclinic-dev-nodes-medium" &&
      aws_eks_node_group.additional[0].instance_types == tolist(["t4g.medium"]) &&
      aws_eks_node_group.additional[0].ami_type == "AL2023_ARM_64_STANDARD" &&
      aws_eks_node_group.additional[0].capacity_type == "ON_DEMAND" &&
      aws_eks_node_group.additional[0].scaling_config[0].min_size == 3 &&
      aws_eks_node_group.additional[0].scaling_config[0].max_size == 3 &&
      aws_eks_node_group.additional[0].scaling_config[0].desired_size == 3 &&
      aws_eks_node_group.additional[0].update_config[0].max_unavailable == 1 &&
      aws_eks_node_group.additional[0].subnet_ids == toset(["subnet-0123456789abcdef0", "subnet-0fedcba9876543210"]) &&
      output.additional_node_group_name == "petclinic-dev-nodes-medium"
    )
    error_message = "The additional group must be petclinic-dev-nodes-medium: 3 x t4g.medium, ON_DEMAND, AL2023 ARM64, on the same subnets."
  }

  assert {
    condition = (
      aws_eks_node_group.this.node_group_name == "petclinic-dev-nodes" &&
      aws_eks_node_group.this.instance_types == tolist(["t4g.small"]) &&
      aws_eks_node_group.this.scaling_config[0].desired_size == 2
    )
    error_message = "The primary node group must keep its name, instance types and sizes."
  }

  assert {
    condition     = aws_eks_node_group.additional[0].labels == aws_eks_node_group.this.labels
    error_message = "The additional group must use the same labels as the primary group."
  }
}

run "bad_suffix_rejected" {
  command = plan

  variables {
    additional_node_group = {
      name_suffix    = "Medium_1"
      instance_types = ["t4g.medium"]
      min_size       = 3
      max_size       = 3
      desired_size   = 3
    }
  }

  expect_failures = [var.additional_node_group]
}

run "x86_instance_type_rejected" {
  command = plan

  variables {
    additional_node_group = {
      name_suffix    = "medium"
      instance_types = ["t3.medium"]
      min_size       = 3
      max_size       = 3
      desired_size   = 3
    }
  }

  expect_failures = [var.additional_node_group]
}

run "min_above_desired_rejected" {
  command = plan

  variables {
    additional_node_group = {
      name_suffix    = "medium"
      instance_types = ["t4g.medium"]
      min_size       = 4
      max_size       = 4
      desired_size   = 3
    }
  }

  expect_failures = [var.additional_node_group]
}

run "desired_above_max_rejected" {
  command = plan

  variables {
    additional_node_group = {
      name_suffix    = "medium"
      instance_types = ["t4g.medium"]
      min_size       = 1
      max_size       = 2
      desired_size   = 3
    }
  }

  expect_failures = [var.additional_node_group]
}

run "zero_min_rejected" {
  command = plan

  variables {
    additional_node_group = {
      name_suffix    = "medium"
      instance_types = ["t4g.medium"]
      min_size       = 0
      max_size       = 3
      desired_size   = 3
    }
  }

  expect_failures = [var.additional_node_group]
}
