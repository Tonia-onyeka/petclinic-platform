# Cluster access tests for the eks module (PETPLAT-14, ADR-0014).
# Run from terraform/modules/eks:
#   terraform init -backend=false
#   terraform test
# Plan-only: the provider skips credential and account checks, so no AWS API is called.
# All principal ARNs below are test fixtures on the AWS documentation account 123456789012;
# they are not real principals. The real administrator ARN is supplied through terraform.tfvars.

provider "aws" {
  region                      = "eu-central-1"
  access_key                  = "test"
  secret_key                  = "test"
  skip_credentials_validation = true
  skip_requesting_account_id  = true
  skip_metadata_api_check     = true
}

variables {
  environment         = "dev"
  subnet_ids          = ["subnet-0123456789abcdef0", "subnet-0fedcba9876543210"]
  cluster_sg_id       = "sg-0123456789abcdef0"
  node_sg_id          = "sg-0fedcba9876543210"
  public_access_cidrs = ["192.0.2.0/24"]
  # Fixture only, not a real add-on version: the EBS CSI version has no default (see variables.tf).
  addon_versions = {
    aws_ebs_csi_driver = "v1.99.0-eksbuild.1"
  }

  access_entries = {
    admin = { principal_arn = "arn:aws:iam::123456789012:role/test-admin" }
  }
}

# --- access entries and policy associations --------------------------------------------

run "admin_entry_defaults" {
  command = plan

  assert {
    condition = (
      length(aws_eks_access_entry.this) == 1 &&
      aws_eks_access_entry.this["admin"].principal_arn == "arn:aws:iam::123456789012:role/test-admin" &&
      aws_eks_access_entry.this["admin"].cluster_name == "petclinic-dev" &&
      aws_eks_access_entry.this["admin"].type == "STANDARD"
    )
    error_message = "One STANDARD access entry for the administrator principal on cluster petclinic-dev is expected."
  }

  assert {
    condition = (
      aws_eks_access_policy_association.this["admin"].policy_arn == "arn:aws:eks::aws:cluster-access-policy/AmazonEKSClusterAdminPolicy" &&
      aws_eks_access_policy_association.this["admin"].principal_arn == "arn:aws:iam::123456789012:role/test-admin" &&
      aws_eks_access_policy_association.this["admin"].access_scope[0].type == "cluster"
    )
    error_message = "The administrator must get AmazonEKSClusterAdminPolicy at cluster scope by default."
  }
}

run "additional_users_and_roles" {
  command = plan

  variables {
    access_entries = {
      admin  = { principal_arn = "arn:aws:iam::123456789012:role/test-admin" }
      viewer = { principal_arn = "arn:aws:iam::123456789012:user/test-viewer", policy_arn = "arn:aws:eks::aws:cluster-access-policy/AmazonEKSViewPolicy" }
      dev    = { principal_arn = "arn:aws:iam::123456789012:role/team/test-developers", policy_arn = "arn:aws:eks::aws:cluster-access-policy/AmazonEKSEditPolicy" }
    }
  }

  assert {
    condition     = toset(keys(aws_eks_access_entry.this)) == toset(["admin", "viewer", "dev"])
    error_message = "One access entry per access_entries key is expected."
  }

  assert {
    condition = (
      aws_eks_access_policy_association.this["viewer"].policy_arn == "arn:aws:eks::aws:cluster-access-policy/AmazonEKSViewPolicy" &&
      aws_eks_access_policy_association.this["dev"].policy_arn == "arn:aws:eks::aws:cluster-access-policy/AmazonEKSEditPolicy" &&
      aws_eks_access_policy_association.this["admin"].policy_arn == "arn:aws:eks::aws:cluster-access-policy/AmazonEKSClusterAdminPolicy"
    )
    error_message = "Each entry must get the policy it asked for."
  }

  assert {
    condition     = aws_eks_access_entry.this["dev"].principal_arn == "arn:aws:iam::123456789012:role/team/test-developers"
    error_message = "A role ARN with a path must be accepted unchanged."
  }
}

run "access_entry_tags" {
  command = plan

  variables {
    tags = {
      Environment = "not-dev"
      Team        = "platform"
    }
  }

  assert {
    condition = (
      aws_eks_access_entry.this["admin"].tags["Environment"] == "dev" &&
      aws_eks_access_entry.this["admin"].tags["Project"] == "petclinic" &&
      aws_eks_access_entry.this["admin"].tags["ManagedBy"] == "terraform" &&
      aws_eks_access_entry.this["admin"].tags["Team"] == "platform"
    )
    error_message = "Access entries must carry the mandatory tags (mandatory values win) plus caller tags."
  }
}

# --- kubeconfig output -----------------------------------------------------------------

run "kubeconfig_command_dev" {
  command = plan

  assert {
    condition     = output.kubeconfig_command == "aws eks update-kubeconfig --name petclinic-dev --region eu-central-1"
    error_message = "kubeconfig_command must be: aws eks update-kubeconfig --name petclinic-dev --region eu-central-1."
  }
}

run "kubeconfig_command_prod" {
  command = plan

  variables {
    environment = "prod"
  }

  assert {
    condition     = output.kubeconfig_command == "aws eks update-kubeconfig --name petclinic-prod --region eu-central-1"
    error_message = "kubeconfig_command must name the prod cluster."
  }
}

# --- principal validation --------------------------------------------------------------

run "no_entries_rejected" {
  command = plan

  variables {
    access_entries = {}
  }

  expect_failures = [var.access_entries]
}

run "no_administrator_rejected" {
  command = plan

  variables {
    access_entries = {
      viewer = { principal_arn = "arn:aws:iam::123456789012:role/test-viewer", policy_arn = "arn:aws:eks::aws:cluster-access-policy/AmazonEKSViewPolicy" }
    }
  }

  expect_failures = [var.access_entries]
}

run "assumed_role_session_arn_rejected" {
  command = plan

  variables {
    access_entries = {
      admin = { principal_arn = "arn:aws:sts::123456789012:assumed-role/test-admin/session" }
    }
  }

  expect_failures = [var.access_entries]
}

run "account_root_rejected" {
  command = plan

  variables {
    access_entries = {
      admin = { principal_arn = "arn:aws:iam::123456789012:root" }
    }
  }

  expect_failures = [var.access_entries]
}

run "malformed_arn_rejected" {
  command = plan

  variables {
    access_entries = {
      admin = { principal_arn = "test-admin" }
    }
  }

  expect_failures = [var.access_entries]
}

run "short_account_id_rejected" {
  command = plan

  variables {
    access_entries = {
      admin = { principal_arn = "arn:aws:iam::12345:role/test-admin" }
    }
  }

  expect_failures = [var.access_entries]
}

run "duplicate_principal_rejected" {
  command = plan

  variables {
    access_entries = {
      admin  = { principal_arn = "arn:aws:iam::123456789012:role/test-admin" }
      second = { principal_arn = "arn:aws:iam::123456789012:role/test-admin" }
    }
  }

  expect_failures = [var.access_entries]
}

run "unknown_policy_rejected" {
  command = plan

  variables {
    access_entries = {
      admin = { principal_arn = "arn:aws:iam::123456789012:role/test-admin" }
      other = { principal_arn = "arn:aws:iam::123456789012:role/test-other", policy_arn = "arn:aws:iam::aws:policy/AdministratorAccess" }
    }
  }

  expect_failures = [var.access_entries]
}

run "invalid_entry_key_rejected" {
  command = plan

  variables {
    access_entries = {
      "Admin User" = { principal_arn = "arn:aws:iam::123456789012:role/test-admin" }
    }
  }

  expect_failures = [var.access_entries]
}

run "user_principal_accepted" {
  command = plan

  variables {
    access_entries = {
      admin = { principal_arn = "arn:aws:iam::123456789012:user/test-admin" }
    }
  }

  assert {
    condition     = aws_eks_access_entry.this["admin"].principal_arn == "arn:aws:iam::123456789012:user/test-admin"
    error_message = "An IAM user ARN is a valid administrator principal."
  }
}

# --- additional coverage from review ----------------------------------------------------

# AmazonEKSAdminPolicy is a valid policy, but it is not a cluster administrator: a set of
# entries that uses it alone must still be rejected.
run "admin_policy_alone_is_not_an_administrator" {
  command = plan

  variables {
    access_entries = {
      ops = { principal_arn = "arn:aws:iam::123456789012:role/test-ops", policy_arn = "arn:aws:eks::aws:cluster-access-policy/AmazonEKSAdminPolicy" }
    }
  }

  expect_failures = [var.access_entries]
}

run "admin_policy_accepted_next_to_an_administrator" {
  command = plan

  variables {
    access_entries = {
      admin = { principal_arn = "arn:aws:iam::123456789012:role/test-admin" }
      ops   = { principal_arn = "arn:aws:iam::123456789012:role/test-ops", policy_arn = "arn:aws:eks::aws:cluster-access-policy/AmazonEKSAdminPolicy" }
    }
  }

  assert {
    condition     = aws_eks_access_policy_association.this["ops"].policy_arn == "arn:aws:eks::aws:cluster-access-policy/AmazonEKSAdminPolicy"
    error_message = "AmazonEKSAdminPolicy must be accepted for non-cluster-admin entries."
  }
}

# IAM Identity Center permission-set roles live under a reserved path and must be accepted.
run "identity_center_role_path_accepted" {
  command = plan

  variables {
    access_entries = {
      admin = { principal_arn = "arn:aws:iam::123456789012:role/aws-reserved/sso.amazonaws.com/eu-central-1/AWSReservedSSO_Test_0123456789abcdef" }
    }
  }

  assert {
    condition     = length(aws_eks_access_entry.this) == 1
    error_message = "An IAM Identity Center role ARN with its reserved path must be accepted."
  }
}

# The ARN pattern is anchored: text before or after a valid ARN is refused.
run "text_before_arn_rejected" {
  command = plan

  variables {
    access_entries = {
      admin = { principal_arn = "x-arn:aws:iam::123456789012:role/test-admin" }
    }
  }

  expect_failures = [var.access_entries]
}

run "text_after_arn_rejected" {
  command = plan

  variables {
    access_entries = {
      admin = { principal_arn = "arn:aws:iam::123456789012:role/test-admin extra" }
    }
  }

  expect_failures = [var.access_entries]
}

run "other_partition_rejected" {
  command = plan

  variables {
    access_entries = {
      admin = { principal_arn = "arn:aws-cn:iam::123456789012:role/test-admin" }
    }
  }

  expect_failures = [var.access_entries]
}

run "uppercase_key_rejected" {
  command = plan

  variables {
    access_entries = {
      Admin = { principal_arn = "arn:aws:iam::123456789012:role/test-admin" }
    }
  }

  expect_failures = [var.access_entries]
}

run "underscore_key_rejected" {
  command = plan

  variables {
    access_entries = {
      admin_user = { principal_arn = "arn:aws:iam::123456789012:role/test-admin" }
    }
  }

  expect_failures = [var.access_entries]
}

# IAM names are case-insensitive: the same role in two spellings is one principal.
run "case_variant_duplicate_principal_rejected" {
  command = plan

  variables {
    access_entries = {
      admin  = { principal_arn = "arn:aws:iam::123456789012:role/Test-Admin" }
      second = { principal_arn = "arn:aws:iam::123456789012:role/test-admin" }
    }
  }

  expect_failures = [var.access_entries]
}
