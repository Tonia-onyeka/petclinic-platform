# Cluster configuration tests for the eks module (PETPLAT-12, ADR-0012/0013/0014).
# Run from terraform/modules/eks:
#   terraform init -backend=false
#   terraform test
# Plan-only: the provider skips credential and account checks, so no AWS API is called.
# All values below are test fixtures (documentation-range CIDR, fake IDs, dummy credentials).
#
# Note: terraform test cannot assert that a resource or block is absent, except where the
# attribute is a list that can be checked for length (encryption_config below). The absence of
# access entry and add-on resources (PETPLAT-14, PETPLAT-84) is covered by plan review
# (expected: 11 managed resources: cluster role, role policy attachment, log group, cluster,
# OIDC provider, node role, 3 node policy attachments, launch template, node group).
# Node group tests are in node_group.tftest.hcl.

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

# Cluster identity, version and the PETPLAT-12 acceptance criteria that the plan can show.
run "cluster_settings" {
  command = plan

  assert {
    condition     = aws_eks_cluster.this.name == "petclinic-dev" && aws_eks_cluster.this.version == "1.36"
    error_message = "Cluster must be named petclinic-dev and default to Kubernetes 1.36 (ADR-0013)."
  }

  assert {
    condition     = aws_eks_cluster.this.enabled_cluster_log_types == toset(["api", "audit", "authenticator"])
    error_message = "Control-plane logging must be exactly api, audit and authenticator."
  }

  assert {
    condition     = aws_eks_cluster.this.vpc_config[0].subnet_ids == toset(["subnet-0123456789abcdef0", "subnet-0fedcba9876543210"])
    error_message = "The cluster must use the subnets passed in subnet_ids."
  }

  assert {
    condition     = aws_eks_cluster.this.vpc_config[0].security_group_ids == toset(["sg-0123456789abcdef0"])
    error_message = "The Terraform cluster security group must be attached as an additional cluster SG (ADR-0012)."
  }

  assert {
    condition     = aws_eks_cluster.this.bootstrap_self_managed_addons == true
    error_message = "bootstrap_self_managed_addons must stay enabled (PETPLAT-84 adopts the default add-ons)."
  }

  assert {
    condition     = length(aws_eks_cluster.this.encryption_config) == 0
    error_message = "No encryption_config block: secrets use the AWS-owned key (ADR-0014)."
  }
}

# Endpoint posture (ADR-0014): public and private, public restricted to the given CIDRs.
run "endpoint_access" {
  command = plan

  assert {
    condition = (
      aws_eks_cluster.this.vpc_config[0].endpoint_private_access == true &&
      aws_eks_cluster.this.vpc_config[0].endpoint_public_access == true &&
      aws_eks_cluster.this.vpc_config[0].public_access_cidrs == toset(["192.0.2.0/24"])
    )
    error_message = "Endpoint must be public and private, with public access limited to public_access_cidrs."
  }
}

# Access and upgrade policy (ADR-0013, ADR-0014).
run "access_and_upgrade_policy" {
  command = plan

  assert {
    condition = (
      aws_eks_cluster.this.access_config[0].authentication_mode == "API_AND_CONFIG_MAP" &&
      aws_eks_cluster.this.access_config[0].bootstrap_cluster_creator_admin_permissions == false
    )
    error_message = "Authentication mode must be API_AND_CONFIG_MAP with creator admin bootstrap disabled."
  }

  assert {
    condition     = aws_eks_cluster.this.upgrade_policy[0].support_type == "STANDARD"
    error_message = "Upgrade policy must be STANDARD."
  }
}

# Cluster IAM role: EKS trust, AmazonEKSClusterPolicy only.
run "cluster_iam_role" {
  command = plan

  assert {
    condition     = aws_iam_role.cluster.name == "petclinic-dev-eks-cluster-role"
    error_message = "Cluster role must be named petclinic-dev-eks-cluster-role."
  }

  # Decode the trust policy and check it exactly: one Allow statement, principal
  # eks.amazonaws.com, action sts:AssumeRole.
  assert {
    condition = (
      length(jsondecode(data.aws_iam_policy_document.cluster_assume_role.json).Statement) == 1 &&
      jsondecode(data.aws_iam_policy_document.cluster_assume_role.json).Statement[0].Effect == "Allow" &&
      jsondecode(data.aws_iam_policy_document.cluster_assume_role.json).Statement[0].Action == "sts:AssumeRole" &&
      jsondecode(data.aws_iam_policy_document.cluster_assume_role.json).Statement[0].Principal.Service == "eks.amazonaws.com"
    )
    error_message = "Cluster role trust policy must be a single Allow of sts:AssumeRole to eks.amazonaws.com."
  }

  assert {
    condition     = aws_iam_role_policy_attachment.cluster_policy.policy_arn == "arn:aws:iam::aws:policy/AmazonEKSClusterPolicy"
    error_message = "AmazonEKSClusterPolicy must be attached to the cluster role."
  }
}

# Control-plane log group: fixed name, bounded retention.
run "log_group_dev" {
  command = plan

  assert {
    condition     = aws_cloudwatch_log_group.cluster.name == "/aws/eks/petclinic-dev/cluster" && aws_cloudwatch_log_group.cluster.retention_in_days == 7
    error_message = "Dev log group must be /aws/eks/petclinic-dev/cluster with 7-day retention."
  }
}

run "log_group_prod" {
  command = plan

  variables {
    environment        = "prod"
    log_retention_days = 30
  }

  assert {
    condition = (
      aws_eks_cluster.this.name == "petclinic-prod" &&
      aws_cloudwatch_log_group.cluster.name == "/aws/eks/petclinic-prod/cluster" &&
      aws_cloudwatch_log_group.cluster.retention_in_days == 30
    )
    error_message = "Prod cluster must be petclinic-prod with a /aws/eks/petclinic-prod/cluster log group retained for 30 days."
  }
}

# OIDC provider: IRSA audience.
run "oidc_provider" {
  command = plan

  assert {
    condition     = aws_iam_openid_connect_provider.cluster.client_id_list == toset(["sts.amazonaws.com"])
    error_message = "The OIDC provider client ID list must be sts.amazonaws.com only."
  }
}

# Mandatory tags win over caller-supplied tags, and extra tags are kept.
run "mandatory_tags_win" {
  command = plan

  variables {
    tags = {
      Environment = "not-dev"
      Team        = "platform"
    }
  }

  assert {
    condition = (
      aws_eks_cluster.this.tags["Project"] == "petclinic" &&
      aws_eks_cluster.this.tags["Environment"] == "dev" &&
      aws_eks_cluster.this.tags["ManagedBy"] == "terraform" &&
      aws_eks_cluster.this.tags["Team"] == "platform"
    )
    error_message = "Cluster tags must carry Project, Environment and ManagedBy (mandatory values win) plus caller tags."
  }

  assert {
    condition = (
      aws_iam_role.cluster.tags["Environment"] == "dev" &&
      aws_cloudwatch_log_group.cluster.tags["Environment"] == "dev" &&
      aws_iam_openid_connect_provider.cluster.tags["Environment"] == "dev"
    )
    error_message = "Role, log group and OIDC provider must carry the mandatory Environment tag."
  }
}
