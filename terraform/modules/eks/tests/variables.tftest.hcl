# Input validation tests for the eks module (PETPLAT-12, ADR-0013, ADR-0014).
# Run from terraform/modules/eks:
#   terraform init -backend=false
#   terraform test
# Plan-only, no AWS API calls. All values are test fixtures (documentation-range CIDRs, fake IDs).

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

# --- public_access_cidrs: restricted, never open ---------------------------------------

run "open_cidr_rejected" {
  command = plan

  variables {
    public_access_cidrs = ["0.0.0.0/0"]
  }

  expect_failures = [var.public_access_cidrs]
}

run "open_cidr_among_others_rejected" {
  command = plan

  variables {
    public_access_cidrs = ["192.0.2.0/24", "0.0.0.0/0"]
  }

  expect_failures = [var.public_access_cidrs]
}

run "empty_cidr_list_rejected" {
  command = plan

  variables {
    public_access_cidrs = []
  }

  expect_failures = [var.public_access_cidrs]
}

run "invalid_cidr_rejected" {
  command = plan

  variables {
    public_access_cidrs = ["not-a-cidr"]
  }

  expect_failures = [var.public_access_cidrs]
}

# Non-canonical prefixes must not slip past the /0 guard (reviewer finding: /00 and /000).
run "zero_prefix_with_leading_zero_rejected" {
  command = plan

  variables {
    public_access_cidrs = ["0.0.0.0/00"]
  }

  expect_failures = [var.public_access_cidrs]
}

run "zero_prefix_with_two_leading_zeros_rejected" {
  command = plan

  variables {
    public_access_cidrs = ["0.0.0.0/000"]
  }

  expect_failures = [var.public_access_cidrs]
}

run "prefix_longer_than_32_rejected" {
  command = plan

  variables {
    public_access_cidrs = ["192.0.2.0/33"]
  }

  expect_failures = [var.public_access_cidrs]
}

run "host_bits_set_rejected" {
  command = plan

  variables {
    public_access_cidrs = ["192.0.2.5/24"]
  }

  expect_failures = [var.public_access_cidrs]
}

run "single_host_cidr_accepted" {
  command = plan

  variables {
    public_access_cidrs = ["198.51.100.7/32"]
  }

  assert {
    condition     = aws_eks_cluster.this.vpc_config[0].public_access_cidrs == toset(["198.51.100.7/32"])
    error_message = "A /32 operator CIDR must be accepted."
  }
}

# --- cluster_version: 1.29 or later ----------------------------------------------------

run "old_version_rejected" {
  command = plan

  variables {
    cluster_version = "1.28"
  }

  expect_failures = [var.cluster_version]
}

run "malformed_version_rejected" {
  command = plan

  variables {
    cluster_version = "latest"
  }

  expect_failures = [var.cluster_version]
}

run "lowest_allowed_version_accepted" {
  command = plan

  variables {
    cluster_version = "1.29"

    # kube-proxy must match the cluster version (fixture value, not a real add-on version).
    addon_versions = {
      kube_proxy         = "v1.29.0-eksbuild.1"
      aws_ebs_csi_driver = "v1.99.0-eksbuild.1"
    }
  }

  assert {
    condition     = aws_eks_cluster.this.version == "1.29"
    error_message = "Version 1.29 is the lowest version the backlog allows."
  }
}

# --- environment, subnets, security group, retention -----------------------------------

run "unknown_environment_rejected" {
  command = plan

  variables {
    environment = "staging"
  }

  expect_failures = [var.environment]
}

run "single_subnet_rejected" {
  command = plan

  variables {
    subnet_ids = ["subnet-0123456789abcdef0"]
  }

  expect_failures = [var.subnet_ids]
}

run "duplicate_subnets_rejected" {
  command = plan

  variables {
    subnet_ids = ["subnet-0123456789abcdef0", "subnet-0123456789abcdef0"]
  }

  expect_failures = [var.subnet_ids]
}

run "malformed_subnet_id_rejected" {
  command = plan

  variables {
    subnet_ids = ["subnet-0123456789abcdef0", "not-a-subnet"]
  }

  expect_failures = [var.subnet_ids]
}

run "odd_length_security_group_id_rejected" {
  command = plan

  variables {
    cluster_sg_id = "sg-0123456789abc"
  }

  expect_failures = [var.cluster_sg_id]
}

run "malformed_security_group_rejected" {
  command = plan

  variables {
    cluster_sg_id = "not-a-security-group"
  }

  expect_failures = [var.cluster_sg_id]
}

run "never_expire_retention_rejected" {
  command = plan

  variables {
    log_retention_days = 0
  }

  expect_failures = [var.log_retention_days]
}

run "unsupported_retention_rejected" {
  command = plan

  variables {
    log_retention_days = 10
  }

  expect_failures = [var.log_retention_days]
}
