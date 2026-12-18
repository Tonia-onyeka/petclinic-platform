# EKS cluster, cluster IAM role, control-plane log group and OIDC provider (PETPLAT-12).
# Spec: docs/technical-spec.md#eks-cluster, #terraform-modules (Module: eks)
# Decisions: ADR-0012 (cluster SG), ADR-0013 (version, upgrade policy), ADR-0014 (endpoint, access, encryption).
#
# PETPLAT-12: cluster, cluster role, log group, OIDC provider.
# PETPLAT-13: node IAM role, launch template (node SG, IMDSv2, encrypted root volume) and
#             managed node group (section "Managed node group" below).
#
# PETPLAT-14: explicit access entries (access_entries) and the kubeconfig command output
#             (section "Cluster access").
# PETPLAT-84: EKS managed add-ons and the EBS CSI IRSA role (section "EKS add-ons and EBS CSI
#             IRSA role" at the end of this file).
#
# Because bootstrap_cluster_creator_admin_permissions is false (ADR-0014), administrators exist
# only through access_entries, which therefore requires at least one administrator entry.

locals {
  name_prefix = "${var.project}-${var.environment}"

  # Must equal the cluster name used by the vpc module in the kubernetes.io/cluster/<name>
  # subnet tag (module vpc, local.cluster_name).
  cluster_name = "${var.project}-${var.environment}"

  # Mandatory tags always win over caller-supplied tags.
  common_tags = merge(var.tags, {
    Project     = var.project
    Environment = var.environment
    ManagedBy   = "terraform"
  })
}

data "aws_partition" "current" {}

# ---------------------------------------------------------------------------
# Cluster IAM role (spec: Cluster IAM Role)
# ---------------------------------------------------------------------------

data "aws_iam_policy_document" "cluster_assume_role" {
  statement {
    sid     = "EKSClusterAssumeRole"
    effect  = "Allow"
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["eks.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "cluster" {
  name               = "${local.name_prefix}-eks-cluster-role"
  assume_role_policy = data.aws_iam_policy_document.cluster_assume_role.json

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-eks-cluster-role"
  })
}

resource "aws_iam_role_policy_attachment" "cluster_policy" {
  role       = aws_iam_role.cluster.name
  policy_arn = "arn:${data.aws_partition.current.partition}:iam::aws:policy/AmazonEKSClusterPolicy"
}

# ---------------------------------------------------------------------------
# Control-plane log group (spec: Cluster Configuration, ADR-0014)
# Created before the cluster so the retention is ours; otherwise EKS creates the group
# with no expiry. CloudWatch Logs encrypts log data at rest by default.
# ---------------------------------------------------------------------------

resource "aws_cloudwatch_log_group" "cluster" {
  name              = "/aws/eks/${local.cluster_name}/cluster"
  retention_in_days = var.log_retention_days

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-eks-cluster-logs"
  })
}

# ---------------------------------------------------------------------------
# EKS cluster
# ---------------------------------------------------------------------------

resource "aws_eks_cluster" "this" {
  name     = local.cluster_name
  role_arn = aws_iam_role.cluster.arn
  version  = var.cluster_version

  enabled_cluster_log_types = ["api", "audit", "authenticator"]

  # EKS installs the default vpc-cni, kube-proxy and coredns add-ons; PETPLAT-84 adopts them
  # with OVERWRITE. Fixed at cluster creation: changing it later replaces the cluster.
  bootstrap_self_managed_addons = true

  access_config {
    authentication_mode = "API_AND_CONFIG_MAP"

    # Administrators are explicit access entries (PETPLAT-14, ADR-0014), not the implicit
    # creator admin. Create-time setting.
    bootstrap_cluster_creator_admin_permissions = false
  }

  # STANDARD: the control plane is upgraded automatically at the end of standard support
  # and never enters paid extended support (ADR-0013).
  upgrade_policy {
    support_type = "STANDARD"
  }

  # No encryption_config block: Kubernetes secrets use EKS default envelope encryption with an
  # AWS-owned key (ADR-0014). No customer-managed KMS key.

  vpc_config {
    subnet_ids = var.subnet_ids

    # Terraform-owned cluster security group, attached in addition to the EKS-managed one (ADR-0012).
    security_group_ids = [var.cluster_sg_id]

    # Public and private endpoint (ADR-0014). Nodes use the private path; the public path is
    # limited to the operator CIDRs.
    endpoint_private_access = true
    endpoint_public_access  = true
    public_access_cidrs     = var.public_access_cidrs
  }

  tags = merge(local.common_tags, {
    Name = local.cluster_name
  })

  depends_on = [
    aws_iam_role_policy_attachment.cluster_policy,
    aws_cloudwatch_log_group.cluster,
  ]
}

# ---------------------------------------------------------------------------
# OIDC provider for IRSA (spec: OIDC Provider)
# No thumbprint_list: AWS provider 5.x allows omitting it and IAM validates the issuer
# against its trusted certificate authorities.
# ---------------------------------------------------------------------------

resource "aws_iam_openid_connect_provider" "cluster" {
  url            = aws_eks_cluster.this.identity[0].oidc[0].issuer
  client_id_list = ["sts.amazonaws.com"]

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-eks-oidc"
  })
}

# ---------------------------------------------------------------------------
# Managed node group (PETPLAT-13)
# Spec: docs/technical-spec.md#managed-node-group, #node-iam-role-policies,
#       #node-security-group-requirement. Decisions: ADR-0012 (node SG), ADR-0013 (AL2023 ARM64),
#       ADR-0014 (IMDS).
# ---------------------------------------------------------------------------

locals {
  # Managed policies required on the node role (spec: Node IAM Role Policies).
  node_policy_arns = toset([
    "arn:${data.aws_partition.current.partition}:iam::aws:policy/AmazonEKSWorkerNodePolicy",
    "arn:${data.aws_partition.current.partition}:iam::aws:policy/AmazonEKS_CNI_Policy",
    "arn:${data.aws_partition.current.partition}:iam::aws:policy/AmazonEC2ContainerRegistryReadOnly",
  ])

  # Mandatory labels always win over caller-supplied labels.
  node_labels = merge(var.node_labels, {
    environment  = var.environment
    "managed-by" = "terraform"
  })
}

data "aws_iam_policy_document" "node_assume_role" {
  statement {
    sid     = "EC2NodeAssumeRole"
    effect  = "Allow"
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "node" {
  name               = "${local.name_prefix}-eks-node-role"
  assume_role_policy = data.aws_iam_policy_document.node_assume_role.json

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-eks-node-role"
  })
}

resource "aws_iam_role_policy_attachment" "node" {
  for_each = local.node_policy_arns

  role       = aws_iam_role.node.name
  policy_arn = each.value
}

# EKS managed node groups do not accept a security group directly. The launch template carries
# the Terraform node SG so that nodes, and therefore pod ENIs, match the SG rules for the ALB
# (8080) and RDS (3306) (ADR-0012). With a launch template the node group's own disk_size and
# remote_access arguments must not be used, so the root volume is defined here.
resource "aws_launch_template" "node" {
  name_prefix            = "${local.name_prefix}-eks-node-"
  description            = "EKS managed node group launch template for ${local.cluster_name}"
  update_default_version = true

  vpc_security_group_ids = [var.node_sg_id]

  # IMDSv2 only. Hop limit 1 keeps pods from reaching the node role (ADR-0014); raise it
  # through node_imds_hop_limit only after verification.
  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = var.node_imds_hop_limit
  }

  # Root volume of the AL2023 AMI. Encrypted with the default EBS key (no customer-managed key).
  block_device_mappings {
    device_name = "/dev/xvda"

    ebs {
      volume_size           = var.node_disk_size
      volume_type           = "gp3"
      encrypted             = true
      delete_on_termination = true
    }
  }

  tag_specifications {
    resource_type = "instance"
    tags = merge(local.common_tags, {
      Name = "${local.name_prefix}-eks-node"
    })
  }

  tag_specifications {
    resource_type = "volume"
    tags = merge(local.common_tags, {
      Name = "${local.name_prefix}-eks-node-root"
    })
  }

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-eks-node-lt"
  })

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_eks_node_group" "this" {
  cluster_name    = aws_eks_cluster.this.name
  node_group_name = "${local.name_prefix}-nodes"
  node_role_arn   = aws_iam_role.node.arn

  # Public subnets (ADR-0001, all-public design).
  subnet_ids = var.subnet_ids

  ami_type       = var.node_ami_type
  capacity_type  = "ON_DEMAND"
  instance_types = var.node_instance_types

  labels = local.node_labels

  scaling_config {
    min_size     = var.node_min_size
    max_size     = var.node_max_size
    desired_size = var.node_desired_size
  }

  update_config {
    max_unavailable = 1
  }

  # Pinned to latest_version, so any launch template content change (security group, IMDS,
  # root volume, or the tags in tag_specifications, which include var.tags) rolls every node,
  # one at a time (update_config). Intended: node changes are deliberate plan changes.
  launch_template {
    id      = aws_launch_template.node.id
    version = aws_launch_template.node.latest_version
  }

  dynamic "taint" {
    for_each = var.node_taints

    content {
      key    = taint.value.key
      value  = taint.value.value
      effect = taint.value.effect
    }
  }

  # Cross-variable check, done here because variable validation cannot reference other
  # variables before Terraform 1.9 (versions.tf allows >= 1.6.0).
  lifecycle {
    precondition {
      condition     = var.node_min_size <= var.node_desired_size && var.node_desired_size <= var.node_max_size
      error_message = "Node group sizes must satisfy node_min_size <= node_desired_size <= node_max_size."
    }
  }

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-nodes"
  })

  # The vpc-cni and kube-proxy add-ons come first: nodes need them to become Ready.
  depends_on = [
    aws_iam_role_policy_attachment.node,
    aws_eks_addon.vpc_cni,
    aws_eks_addon.kube_proxy,
  ]
}

# Optional second managed node group for a blue-green change of instance type. The primary group
# (aws_eks_node_group.this) is never replaced: its instance types cannot change in place, so a
# new group with a different name runs beside it and the primary group is removed later in a
# separate plan. It shares the primary group's role, launch template, subnets, labels and taints.
# Do not change the launch template while both groups exist: both groups are pinned to its
# latest version and would roll their nodes.
resource "aws_eks_node_group" "additional" {
  count = var.additional_node_group == null ? 0 : 1

  cluster_name    = aws_eks_cluster.this.name
  node_group_name = "${local.name_prefix}-nodes-${var.additional_node_group.name_suffix}"
  node_role_arn   = aws_iam_role.node.arn

  subnet_ids = var.subnet_ids

  ami_type       = var.node_ami_type
  capacity_type  = "ON_DEMAND"
  instance_types = var.additional_node_group.instance_types

  labels = local.node_labels

  scaling_config {
    min_size     = var.additional_node_group.min_size
    max_size     = var.additional_node_group.max_size
    desired_size = var.additional_node_group.desired_size
  }

  update_config {
    max_unavailable = 1
  }

  launch_template {
    id      = aws_launch_template.node.id
    version = aws_launch_template.node.latest_version
  }

  dynamic "taint" {
    for_each = var.node_taints

    content {
      key    = taint.value.key
      value  = taint.value.value
      effect = taint.value.effect
    }
  }

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-nodes-${var.additional_node_group.name_suffix}"
  })

  depends_on = [
    aws_iam_role_policy_attachment.node,
    aws_eks_addon.vpc_cni,
    aws_eks_addon.kube_proxy,
  ]
}

# ---------------------------------------------------------------------------
# Cluster access (PETPLAT-14)
# Spec: docs/technical-spec.md#cluster-access. Decision: ADR-0014.
# Administrators are explicit access entries: the cluster is created with the implicit
# creator admin disabled. The principal ARNs come from the caller (access_entries), never
# from code. Operations (adding and removing users, recovery): docs/runbook.md.
# ---------------------------------------------------------------------------

data "aws_region" "current" {}

resource "aws_eks_access_entry" "this" {
  for_each = var.access_entries

  cluster_name  = aws_eks_cluster.this.name
  principal_arn = each.value.principal_arn
  type          = "STANDARD"

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-access-${each.key}"
  })
}

# Cluster-scoped access policy per entry. The default policy is AmazonEKSClusterAdminPolicy.
resource "aws_eks_access_policy_association" "this" {
  for_each = var.access_entries

  cluster_name  = aws_eks_cluster.this.name
  principal_arn = aws_eks_access_entry.this[each.key].principal_arn
  policy_arn    = each.value.policy_arn

  access_scope {
    type = "cluster"
  }
}

# ---------------------------------------------------------------------------
# EKS add-ons and EBS CSI IRSA role (PETPLAT-84)
# Spec: docs/technical-spec.md#eks-managed-add-ons, #irsa-roles. Decision: ADR-0013 (versions per
# Kubernetes version), ADR-0014 (IMDS hop limit).
#
# The cluster is created with bootstrap_self_managed_addons = true, so EKS installs default
# vpc-cni, kube-proxy and coredns. The aws_eks_addon resources adopt them with OVERWRITE, which
# turns them into managed add-ons at the pinned versions.
#
# Ordering (no circular dependency: the node group depends on vpc-cni and kube-proxy only):
#   cluster -> vpc-cni, kube-proxy -> node group -> coredns, aws-ebs-csi-driver
# vpc-cni and kube-proxy are needed for nodes to become Ready. CoreDNS and the EBS CSI driver run
# pods and stay degraded until nodes exist, so they wait for the node group.
#
# Verifying the order: depends_on cannot be seen by `terraform test`. Run
#   terraform -chdir=terraform/modules/eks graph | grep -E 'aws_eks_(addon|node_group)'
# Each `A -> B` edge means A depends on B. Expected: node_group -> addon.vpc_cni and
# addon.kube_proxy; addon.coredns and addon.ebs_csi_driver -> node_group; no cycle.
# ---------------------------------------------------------------------------

locals {
  # Issuer host and path without https://, as used in the IRSA trust policy condition keys.
  oidc_issuer_host = trimprefix(aws_eks_cluster.this.identity[0].oidc[0].issuer, "https://")

  ebs_csi_service_account = "system:serviceaccount:kube-system:ebs-csi-controller-sa"
}

resource "aws_eks_addon" "vpc_cni" {
  cluster_name  = aws_eks_cluster.this.name
  addon_name    = "vpc-cni"
  addon_version = var.addon_versions.vpc_cni

  # PETPLAT-67: enforce Kubernetes NetworkPolicies (standard mode).
  configuration_values = jsonencode({
    enableNetworkPolicy = "true"
  })

  resolve_conflicts_on_create = "OVERWRITE"
  resolve_conflicts_on_update = "OVERWRITE"

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-addon-vpc-cni"
  })
}

resource "aws_eks_addon" "kube_proxy" {
  cluster_name  = aws_eks_cluster.this.name
  addon_name    = "kube-proxy"
  addon_version = var.addon_versions.kube_proxy

  resolve_conflicts_on_create = "OVERWRITE"
  resolve_conflicts_on_update = "OVERWRITE"

  # kube-proxy versions follow the Kubernetes version (v1.36.x for 1.36). Checked here, not in the
  # variable validation, because cross-variable validation needs Terraform >= 1.9. It stops a
  # cluster_version bump from leaving a stale kube-proxy pin behind.
  lifecycle {
    precondition {
      condition     = startswith(var.addon_versions.kube_proxy, "v${var.cluster_version}.")
      error_message = "addon_versions.kube_proxy (${var.addon_versions.kube_proxy}) does not match cluster_version ${var.cluster_version}; kube-proxy versions start with v<cluster_version>."
    }
  }

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-addon-kube-proxy"
  })
}

resource "aws_eks_addon" "coredns" {
  cluster_name  = aws_eks_cluster.this.name
  addon_name    = "coredns"
  addon_version = var.addon_versions.coredns

  resolve_conflicts_on_create = "OVERWRITE"
  resolve_conflicts_on_update = "OVERWRITE"

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-addon-coredns"
  })

  depends_on = [aws_eks_node_group.this]
}

# IRSA role for the EBS CSI controller (spec: IRSA Roles). The trust policy is built with
# jsonencode, not an IAM policy document data source like the cluster and node roles, because
# the mocked-provider test (tests-mock/irsa.tftest.hcl) replaces every data source with random
# text; with jsonencode the service account and audience conditions can still be asserted.
resource "aws_iam_role" "ebs_csi" {
  name = "${local.name_prefix}-ebs-csi-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid    = "EBSCSIControllerAssumeRoleWithWebIdentity"
      Effect = "Allow"
      Principal = {
        Federated = aws_iam_openid_connect_provider.cluster.arn
      }
      Action = "sts:AssumeRoleWithWebIdentity"
      Condition = {
        StringEquals = {
          "${local.oidc_issuer_host}:sub" = local.ebs_csi_service_account
          "${local.oidc_issuer_host}:aud" = "sts.amazonaws.com"
        }
      }
    }]
  })

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-ebs-csi-role"
  })
}

# AmazonEBSCSIDriverPolicy, as the spec and the PETPLAT-84 acceptance criteria require.
resource "aws_iam_role_policy_attachment" "ebs_csi" {
  role       = aws_iam_role.ebs_csi.name
  policy_arn = "arn:${data.aws_partition.current.partition}:iam::aws:policy/service-role/AmazonEBSCSIDriverPolicy"
}

resource "aws_eks_addon" "ebs_csi_driver" {
  cluster_name  = aws_eks_cluster.this.name
  addon_name    = "aws-ebs-csi-driver"
  addon_version = var.addon_versions.aws_ebs_csi_driver

  service_account_role_arn = aws_iam_role.ebs_csi.arn

  # Controller replica count through the add-on schema (controller.replicaCount, default 2, minimum 1).
  # Do not scale the Deployment with kubectl: the add-on would revert it.
  configuration_values = jsonencode({
    controller = {
      replicaCount = var.ebs_csi_controller_replicas
    }
  })

  resolve_conflicts_on_create = "OVERWRITE"
  resolve_conflicts_on_update = "OVERWRITE"

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-addon-aws-ebs-csi-driver"
  })

  depends_on = [
    aws_eks_node_group.this,
    aws_iam_role_policy_attachment.ebs_csi,
  ]
}

# PETPLAT-72: Metrics Server (community add-on) for kubectl top and HPA. It needs no IAM role.
# It runs pods, so it waits for the node group like coredns.
resource "aws_eks_addon" "metrics_server" {
  cluster_name  = aws_eks_cluster.this.name
  addon_name    = "metrics-server"
  addon_version = var.addon_versions.metrics_server

  # Requests and limits of the metrics-server container (add-on schema: resources).
  configuration_values = jsonencode({
    resources = {
      requests = {
        cpu    = "50m"
        memory = "128Mi"
      }
      limits = {
        memory = "512Mi"
      }
    }
  })

  resolve_conflicts_on_create = "OVERWRITE"
  resolve_conflicts_on_update = "OVERWRITE"

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-addon-metrics-server"
  })

  depends_on = [aws_eks_node_group.this]
}
