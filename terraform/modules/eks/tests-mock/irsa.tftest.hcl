# IRSA and wiring tests with a mocked AWS provider (PETPLAT-84, ADR-0014).
# Requires Terraform 1.7 or later (mock_provider). Run from terraform/modules/eks:
#   terraform init -backend=false
#   terraform test -test-directory=tests-mock
# The default `terraform test` (tests/ directory) does not need 1.7 and does not run this file.
#
# Why a mock: the trust policy of the EBS CSI role contains the cluster's OIDC issuer, which AWS
# assigns when the cluster is created, so a plan cannot show it. Here the provider is mocked and
# the computed values below are fixtures. Nothing is created and no AWS API is called.

mock_provider "aws" {}

override_data {
  target = data.aws_partition.current
  values = {
    partition = "aws"
  }
}

override_data {
  target = data.aws_region.current
  values = {
    name = "eu-central-1"
  }
}

# The cluster and node role trust policies are IAM policy document data sources, which the mock
# would fill with random text; they are not under test here, so they get valid placeholder JSON.
override_data {
  target = data.aws_iam_policy_document.cluster_assume_role
  values = {
    json = "{\"Version\":\"2012-10-17\",\"Statement\":[{\"Effect\":\"Allow\",\"Action\":\"sts:AssumeRole\",\"Principal\":{\"Service\":\"eks.amazonaws.com\"}}]}"
  }
}

override_data {
  target = data.aws_iam_policy_document.node_assume_role
  values = {
    json = "{\"Version\":\"2012-10-17\",\"Statement\":[{\"Effect\":\"Allow\",\"Action\":\"sts:AssumeRole\",\"Principal\":{\"Service\":\"ec2.amazonaws.com\"}}]}"
  }
}

override_resource {
  target = aws_eks_cluster.this
  values = {
    arn      = "arn:aws:eks:eu-central-1:123456789012:cluster/petclinic-dev"
    endpoint = "https://TESTCLUSTERID0123456789.gr7.eu-central-1.eks.amazonaws.com"
    certificate_authority = [{
      data = "dGVzdA=="
    }]
    identity = [{
      oidc = [{
        issuer = "https://oidc.eks.eu-central-1.amazonaws.com/id/TESTCLUSTERID0123456789"
      }]
    }]
  }
}

override_resource {
  target = aws_iam_openid_connect_provider.cluster
  values = {
    arn = "arn:aws:iam::123456789012:oidc-provider/oidc.eks.eu-central-1.amazonaws.com/id/TESTCLUSTERID0123456789"
  }
}

override_resource {
  target = aws_launch_template.node
  values = {
    id             = "lt-0123456789abcdef0"
    latest_version = 1
  }
}

override_resource {
  target = aws_iam_role.cluster
  values = {
    arn = "arn:aws:iam::123456789012:role/petclinic-dev-eks-cluster-role"
  }
}

override_resource {
  target = aws_iam_role.node
  values = {
    arn = "arn:aws:iam::123456789012:role/petclinic-dev-eks-node-role"
  }
}

override_resource {
  target = aws_iam_role.ebs_csi
  values = {
    arn = "arn:aws:iam::123456789012:role/petclinic-dev-ebs-csi-role"
  }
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

run "ebs_csi_trust_policy" {
  command = apply

  assert {
    condition     = length(jsondecode(aws_iam_role.ebs_csi.assume_role_policy).Statement) == 1
    error_message = "The EBS CSI trust policy must have exactly one statement."
  }

  assert {
    condition = (
      jsondecode(aws_iam_role.ebs_csi.assume_role_policy).Statement[0].Effect == "Allow" &&
      jsondecode(aws_iam_role.ebs_csi.assume_role_policy).Statement[0].Action == "sts:AssumeRoleWithWebIdentity" &&
      jsondecode(aws_iam_role.ebs_csi.assume_role_policy).Statement[0].Principal.Federated == "arn:aws:iam::123456789012:oidc-provider/oidc.eks.eu-central-1.amazonaws.com/id/TESTCLUSTERID0123456789"
    )
    error_message = "The role must be assumable only through web identity from the cluster's OIDC provider."
  }

  # Exactly the two conditions of the spec template, both StringEquals (no wildcards).
  assert {
    condition = (
      keys(jsondecode(aws_iam_role.ebs_csi.assume_role_policy).Statement[0].Condition) == ["StringEquals"] &&
      jsondecode(aws_iam_role.ebs_csi.assume_role_policy).Statement[0].Condition.StringEquals == {
        "oidc.eks.eu-central-1.amazonaws.com/id/TESTCLUSTERID0123456789:sub" = "system:serviceaccount:kube-system:ebs-csi-controller-sa"
        "oidc.eks.eu-central-1.amazonaws.com/id/TESTCLUSTERID0123456789:aud" = "sts.amazonaws.com"
      }
    )
    error_message = "The trust policy must be limited to the kube-system/ebs-csi-controller-sa service account and the sts.amazonaws.com audience."
  }

  assert {
    condition     = aws_iam_role_policy_attachment.ebs_csi.policy_arn == "arn:aws:iam::aws:policy/service-role/AmazonEBSCSIDriverPolicy" && aws_iam_role_policy_attachment.ebs_csi.role == "petclinic-dev-ebs-csi-role"
    error_message = "AmazonEBSCSIDriverPolicy must be attached to the EBS CSI role."
  }
}

run "wiring_and_outputs" {
  command = apply

  assert {
    condition     = aws_eks_addon.ebs_csi_driver.service_account_role_arn == aws_iam_role.ebs_csi.arn
    error_message = "The EBS CSI add-on must use the IRSA role."
  }

  assert {
    condition     = output.ebs_csi_role_arn == "arn:aws:iam::123456789012:role/petclinic-dev-ebs-csi-role"
    error_message = "ebs_csi_role_arn must return the role ARN."
  }

  assert {
    condition     = output.oidc_provider_url == "oidc.eks.eu-central-1.amazonaws.com/id/TESTCLUSTERID0123456789"
    error_message = "oidc_provider_url must be the issuer without https://."
  }

  assert {
    condition     = output.oidc_provider_arn == "arn:aws:iam::123456789012:oidc-provider/oidc.eks.eu-central-1.amazonaws.com/id/TESTCLUSTERID0123456789"
    error_message = "oidc_provider_arn must be the OIDC provider ARN."
  }

  assert {
    condition     = output.kubeconfig_command == "aws eks update-kubeconfig --name petclinic-dev --region eu-central-1"
    error_message = "kubeconfig_command must name the dev cluster and region."
  }
}
