# EKS add-on tests for the eks module (PETPLAT-84, ADR-0013, ADR-0014).
# Run from terraform/modules/eks:
#   terraform init -backend=false
#   terraform test
# Plan-only: the provider skips credential and account checks, so no AWS API is called.
# The EBS CSI driver version below, and v1.99.0-eksbuild.1, v1.35.3-eksbuild.69 and
# v1.36.0-minimal-eksbuild.1 in the runs, are fixtures that only test the version syntax and the
# kube-proxy check; they are not necessarily real add-on versions. Role and trust policy content
# cannot be seen in a plan (the OIDC issuer is unknown until the cluster exists); that is tested
# with a mocked provider in tests-mock/irsa.tftest.hcl (Terraform 1.7 or later).
#
# Add-on ordering (depends_on) cannot be tested here. Verify it with `terraform graph`; see the
# comment above the add-on section in main.tf.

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
  addon_versions = {
    aws_ebs_csi_driver = "v1.99.0-eksbuild.1"
  }
  access_entries = {
    admin = { principal_arn = "arn:aws:iam::123456789012:role/test-admin" }
  }
}

# --- add-on resources ------------------------------------------------------------------

run "five_managed_addons" {
  command = plan

  assert {
    condition = (
      aws_eks_addon.vpc_cni.addon_name == "vpc-cni" &&
      aws_eks_addon.kube_proxy.addon_name == "kube-proxy" &&
      aws_eks_addon.coredns.addon_name == "coredns" &&
      aws_eks_addon.ebs_csi_driver.addon_name == "aws-ebs-csi-driver" &&
      aws_eks_addon.metrics_server.addon_name == "metrics-server"
    )
    error_message = "The five add-ons vpc-cni, kube-proxy, coredns, aws-ebs-csi-driver and metrics-server must be managed."
  }

  assert {
    condition = alltrue([
      for a in [aws_eks_addon.vpc_cni, aws_eks_addon.kube_proxy, aws_eks_addon.coredns, aws_eks_addon.ebs_csi_driver, aws_eks_addon.metrics_server] :
      a.cluster_name == "petclinic-dev"
    ])
    error_message = "All add-ons must belong to the petclinic-dev cluster."
  }
}

run "default_versions_pinned_for_1_36" {
  command = plan

  assert {
    condition = (
      aws_eks_addon.vpc_cni.addon_version == "v1.23.2-eksbuild.12" &&
      aws_eks_addon.kube_proxy.addon_version == "v1.36.0-eksbuild.65" &&
      aws_eks_addon.coredns.addon_version == "v1.14.7-eksbuild.35" &&
      aws_eks_addon.ebs_csi_driver.addon_version == "v1.99.0-eksbuild.1" &&
      aws_eks_addon.metrics_server.addon_version == "v0.9.1-eksbuild.4"
    )
    error_message = "Defaults must be the documented 1.36 versions; the EBS CSI version comes from the caller."
  }
}

run "overwrite_conflict_resolution" {
  command = plan

  assert {
    condition = alltrue([
      for a in [aws_eks_addon.vpc_cni, aws_eks_addon.kube_proxy, aws_eks_addon.coredns, aws_eks_addon.ebs_csi_driver, aws_eks_addon.metrics_server] :
      a.resolve_conflicts_on_create == "OVERWRITE" && a.resolve_conflicts_on_update == "OVERWRITE"
    ])
    error_message = "Every add-on must use OVERWRITE for create and update conflicts."
  }
}

run "metrics_server_resources" {
  command = plan

  assert {
    condition = (
      jsondecode(aws_eks_addon.metrics_server.configuration_values).resources.requests.cpu == "50m" &&
      jsondecode(aws_eks_addon.metrics_server.configuration_values).resources.requests.memory == "128Mi" &&
      jsondecode(aws_eks_addon.metrics_server.configuration_values).resources.limits.memory == "512Mi"
    )
    error_message = "Metrics Server must have the project's resource requests and memory limit."
  }
}

run "metrics_server_version_override" {
  command = plan

  variables {
    addon_versions = {
      metrics_server     = "v0.9.1-eksbuild.3"
      aws_ebs_csi_driver = "v1.99.0-eksbuild.1"
    }
  }

  assert {
    condition     = aws_eks_addon.metrics_server.addon_version == "v0.9.1-eksbuild.3"
    error_message = "addon_versions.metrics_server must override the pinned default."
  }
}

run "ebs_csi_role_and_policy" {
  command = plan

  assert {
    condition     = aws_iam_role.ebs_csi.name == "petclinic-dev-ebs-csi-role"
    error_message = "The EBS CSI role must be named petclinic-dev-ebs-csi-role."
  }

  assert {
    condition     = aws_iam_role_policy_attachment.ebs_csi.policy_arn == "arn:aws:iam::aws:policy/service-role/AmazonEBSCSIDriverPolicy"
    error_message = "AmazonEBSCSIDriverPolicy must be attached to the EBS CSI role."
  }
}

run "prod_names" {
  command = plan

  variables {
    environment = "prod"
  }

  assert {
    condition     = aws_iam_role.ebs_csi.name == "petclinic-prod-ebs-csi-role" && aws_eks_addon.coredns.cluster_name == "petclinic-prod"
    error_message = "Prod must use petclinic-prod-ebs-csi-role and the petclinic-prod cluster."
  }
}

run "addon_and_role_tags" {
  command = plan

  variables {
    tags = {
      Environment = "not-dev"
      Team        = "platform"
    }
  }

  assert {
    condition = (
      aws_eks_addon.ebs_csi_driver.tags["Environment"] == "dev" &&
      aws_eks_addon.ebs_csi_driver.tags["Team"] == "platform" &&
      aws_eks_addon.vpc_cni.tags["ManagedBy"] == "terraform" &&
      aws_iam_role.ebs_csi.tags["Project"] == "petclinic"
    )
    error_message = "Add-ons and the EBS CSI role must carry the mandatory tags (mandatory values win) plus caller tags."
  }
}

# --- version pinning --------------------------------------------------------------------

run "latest_rejected" {
  command = plan

  variables {
    addon_versions = {
      coredns            = "latest"
      aws_ebs_csi_driver = "v1.99.0-eksbuild.1"
    }
  }

  expect_failures = [var.addon_versions]
}

run "version_without_build_suffix_rejected" {
  command = plan

  variables {
    addon_versions = {
      aws_ebs_csi_driver = "v1.99.0"
    }
  }

  expect_failures = [var.addon_versions]
}

run "minimal_kube_proxy_image_accepted" {
  command = plan

  variables {
    addon_versions = {
      kube_proxy         = "v1.36.0-minimal-eksbuild.1"
      aws_ebs_csi_driver = "v1.99.0-eksbuild.1"
    }
  }

  assert {
    condition     = aws_eks_addon.kube_proxy.addon_version == "v1.36.0-minimal-eksbuild.1"
    error_message = "A minimal kube-proxy image version must be accepted."
  }
}

# The EBS CSI driver version (addon_versions.aws_ebs_csi_driver) has no default: AWS does not
# publish it per Kubernetes version in its documentation. Leaving it out is an error, not a silent
# default (Terraform reports "Invalid value for input variable"; observed when a test omitted
# it). That cannot be asserted here: expect_failures only matches custom validation conditions,
# not the type-conversion error for a missing required object attribute. Every run in this
# directory sets the attribute in the file-level variables block, so a regression that gave it a
# default would not be caught by a test; review variables.tf when changing addon_versions.

# Kubernetes version upgrade order (runbook): cluster_version and addon_versions.kube_proxy change
# together in one plan. Changing only cluster_version is refused (next run); changing both is
# accepted (the run after it).
run "kube_proxy_must_match_cluster_version" {
  command = plan

  variables {
    cluster_version = "1.35"
  }

  expect_failures = [aws_eks_addon.kube_proxy]
}

run "matching_kube_proxy_for_other_cluster_version_accepted" {
  command = plan

  variables {
    cluster_version = "1.35"
    addon_versions = {
      kube_proxy         = "v1.35.3-eksbuild.69"
      aws_ebs_csi_driver = "v1.99.0-eksbuild.1"
    }
  }

  assert {
    condition     = aws_eks_addon.kube_proxy.addon_version == "v1.35.3-eksbuild.69"
    error_message = "A kube-proxy version matching the cluster version must be accepted."
  }
}
