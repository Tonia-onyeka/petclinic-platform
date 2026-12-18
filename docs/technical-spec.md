# Technical Specification — Petclinic Platform

> **Purpose:** Single source of truth for all infrastructure values. Jira stories reference sections of this document via anchor links. Read the relevant section before implementing any story.
>
> **Convention:** Dev environment is built during the course. Prod values are defined here but implementation is a **student assignment** unless noted otherwise.
>
> **Current deployment state (2026-12-11):** Dev is deployed through **Argo CD and the Helm chart** (`helm/petclinic-service/` with `helm-values/`), not through the Kustomize overlays. Seven of the eight Dev applications are Synced and Healthy; `genai-service-dev` is OutOfSync / Missing because the `openai-api-key` secret is not configured. Prod Argo CD manifests are prepared but **not applied**, and nothing is deployed to Prod. Kustomize and plain-manifest material in this document is labelled historical design. See [GitOps with ArgoCD](#gitops-with-argocd).

---

## Table of Contents

1. [General Project Parameters](#general-project-parameters)
2. [Terraform State Backend](#terraform-state-backend)
3. [VPC Network Design](#vpc-network-design)
4. [Security Groups](#security-groups)
5. [EKS Cluster](#eks-cluster)
6. [ECR Container Registry](#ecr-container-registry)
7. [RDS Database](#rds-database)
8. [Secrets Management](#secrets-management)
9. [DNS and Ingress](#dns-and-ingress)
10. [Application Services](#application-services)
11. [Kubernetes Manifests](#kubernetes-manifests)
12. [Kubernetes Overlays](#kubernetes-overlays)
13. [CI/CD Pipeline](#cicd-pipeline)
14. [Observability](#observability)
15. [IRSA Roles](#irsa-roles)
16. [Security Controls](#security-controls)
17. [Scaling and Cost](#scaling-and-cost)
18. [Docker Build](#docker-build)
19. [Terraform Modules](#terraform-modules)
20. [Helm Charts](#helm-charts)
21. [GitOps with ArgoCD](#gitops-with-argocd)
22. [Karpenter (Node Autoscaling)](#karpenter-node-autoscaling)
23. [ADR Index](#adr-index)

---

## General Project Parameters

| Parameter | Value |
|-----------|-------|
| AWS Region | `eu-central-1` |
| Availability Zones | `eu-central-1a`, `eu-central-1b` |
| Project Name | `petclinic` |
| Naming Convention | `petclinic-{env}-{resource}` (e.g., `petclinic-dev-vpc`, `petclinic-prod-eks`) |
| Environments | `dev`, `prod` |
| Terraform Version | `>= 1.6.0` |
| AWS Provider Version | `~> 5.0` |
| Spring Boot Version | `4.0.1` (parent POM: `org.springframework.boot:spring-boot-starter-parent`) |
| Spring Cloud Version | `2025.1.0` (Oakwood) |
| Java Version | `17` |

### Required Tags (All AWS Resources)

| Tag Key | Value | Purpose |
|---------|-------|---------|
| `Project` | `petclinic` | Cost allocation, resource grouping |
| `Environment` | `dev` or `prod` | Environment identification |
| `ManagedBy` | `terraform` | Drift detection, ownership |

These tags are applied via `default_tags` in the AWS provider configuration. Modules accept an additional `tags` variable to merge service-specific tags.

### Optional Tags

| Tag Key | Example | When Used |
|---------|---------|-----------|
| `Service` | `customers-service` | Per-service resources (ECR repos, log groups) |
| `Component` | `networking`, `compute` | Module-level classification |

---

## Terraform State Backend

| Parameter | Value |
|-----------|-------|
| Backend Type | S3 with DynamoDB locking |
| S3 Bucket | `petclinic-terraform-state-{account-id}` |
| S3 Encryption | AES256 (SSE-S3) |
| S3 Versioning | Enabled |
| S3 Public Access | All blocked (4 settings) |
| DynamoDB Table | `petclinic-terraform-locks` |
| DynamoDB Partition Key | `LockID` (String) |

### Per-Environment State Keys

| Environment | State Key | Purpose |
|-------------|-----------|---------|
| Dev | `petclinic/dev/terraform.tfstate` | Dev infrastructure state |
| Prod | `petclinic/prod/terraform.tfstate` | Prod infrastructure state |

### Bootstrap Script

`scripts/bootstrap-state.sh` provisions the S3 bucket and DynamoDB table. It is:
- Idempotent (safe to run multiple times)
- Accepts `--region` parameter (default: `eu-central-1`)
- Run once before `terraform init`

---

## VPC Network Design

### Architecture Decision

All-public subnet design. No NAT Gateway, no private subnets, no VPC endpoints. Security groups are the perimeter. Saves ~$35-65/month per student. See [ADR-0001](#adr-index).

### CIDR Allocation

| Parameter | Dev | Prod |
|-----------|-----|------|
| VPC CIDR | `10.0.0.0/16` (65,536 IPs) | `10.1.0.0/16` (65,536 IPs) |
| Public Subnet 1 (AZ a) | `10.0.1.0/24` (251 usable) | `10.1.1.0/24` (251 usable) |
| Public Subnet 2 (AZ b) | `10.0.2.0/24` (251 usable) | `10.1.2.0/24` (251 usable) |

CIDRs are non-overlapping to allow future VPC peering if needed.

### VPC Settings

| Setting | Value |
|---------|-------|
| DNS Support | `true` |
| DNS Hostnames | `true` |
| Internet Gateway | 1 per VPC, attached |
| Route Table | 1 public route table, `0.0.0.0/0` → IGW |
| NAT Gateway | None (intentional) |
| VPC Endpoints | None (not needed with public subnets) |

### Subnet Settings

| Setting | Value |
|---------|-------|
| `map_public_ip_on_launch` | `true` |
| AZ distribution | 2 subnets across 2 AZs |

### EKS Subnet Tags (Required)

| Tag Key | Value | Purpose |
|---------|-------|---------|
| `kubernetes.io/cluster/petclinic-{env}` | `shared` | EKS cluster association |
| `kubernetes.io/role/elb` | `1` | ALB subnet discovery |

---

## Security Groups

Four security groups per environment. Security groups are the **primary access control boundary** in this all-public design.

### EKS Cluster Security Group

| Rule | Type | Protocol | Port | Source/Destination |
|------|------|----------|------|--------------------|
| API Server access from nodes | Ingress | TCP | 443 | EKS Node SG |
| API Server access from nodes | Egress | All | All | `0.0.0.0/0` |

### EKS Node Security Group

| Rule | Type | Protocol | Port | Source/Destination |
|------|------|----------|------|--------------------|
| All from cluster SG | Ingress | All | All | EKS Cluster SG |
| Inter-node communication | Ingress | All | All | Self (EKS Node SG) |
| Kubelet API from cluster | Ingress | TCP | 10250 | EKS Cluster SG |
| ALB to pods (traffic and health checks) | Ingress | TCP | 8080 | ALB SG |
| All outbound | Egress | All | All | `0.0.0.0/0` |

### RDS Security Group

| Rule | Type | Protocol | Port | Source/Destination |
|------|------|----------|------|--------------------|
| MySQL from nodes | Ingress | TCP | 3306 | EKS Node SG |
| No other ingress | — | — | — | — |

**Critical:** RDS SG allows `3306` from EKS Node SG **only**. Never `0.0.0.0/0`.

### ALB Security Group

| Rule | Type | Protocol | Port | Source/Destination |
|------|------|----------|------|--------------------|
| HTTP from internet | Ingress | TCP | 80 | `0.0.0.0/0` |
| HTTPS from internet | Ingress | TCP | 443 | `0.0.0.0/0` |
| ALB to pods (traffic and health checks) | Egress | TCP | 8080 | EKS Node SG |

**No NodePort rules.** The ALB uses `target-type: ip` and every Service is ClusterIP, so nothing listens on 30000-32767 and no rule opens that range. Port 8080 carries both api-gateway traffic and health checks (`healthcheck-port: "8080"`). See [ADR-0012](#adr-index).

### VPC Default Security Group

The security group AWS creates automatically with each VPC is managed by Terraform (`aws_default_security_group`) and all of its ingress and egress rules are removed. It is intentionally left unused: no resource is attached to it, and the four dedicated security groups above are the only ones that control traffic. It is tagged `petclinic-{env}-default-sg-unused` and is in addition to the four security groups per environment.

### ALB Security Group Ownership

Terraform owns the ALB security group and all ALB-to-node rules (ADR-0012). The AWS Load Balancer Controller must not create or modify security groups for the petclinic ALB.

| Concern | Decision |
|---------|----------|
| Frontend (ALB) SG | The Terraform `alb` SG (`alb_sg_id`), attached via the Ingress annotation `alb.ingress.kubernetes.io/security-groups` |
| Backend rules on node SG | Terraform only (`ALB to pods`, TCP 8080). The Ingress sets `alb.ingress.kubernetes.io/manage-backend-security-group-rules: "false"` explicitly |
| Controller auto-created SG | Not used. Omitting the `security-groups` annotation would make the controller create its own frontend SG and edit the node/pod SG, leaving the Terraform ALB SG unused |
| Node SG on pod ENIs | Required. The managed node group must use the Terraform `eks_node` SG (see [Node Security Group Requirement](#node-security-group-requirement)) |

Verified against the AWS Load Balancer Controller documentation (`docs/guide/ingress/annotations.md`, `docs/deploy/security_groups.md`): with a custom `security-groups` annotation the controller adds no backend rules by default, and `manage-backend-security-group-rules` applies only in that case. The controller version is not yet pinned. Proposed follow-up (not yet in the Jira backlog): pin the controller version when it is installed (PETPLAT-29) and re-check these annotations against that release.

---

## EKS Cluster

### Cluster Configuration

| Parameter | Dev | Prod |
|-----------|-----|------|
| Cluster Name | `petclinic-dev` | `petclinic-prod` |
| Kubernetes Version | `1.36` | `1.36` |
| API Server Endpoint | Public and private; public access restricted to `public_access_cidrs` | Public and private; public access restricted to `public_access_cidrs` |
| Authentication Mode | `API_AND_CONFIG_MAP` | `API_AND_CONFIG_MAP` |
| Bootstrap Cluster Creator Admin | `false` (explicit access entries, see [Cluster Access](#cluster-access)) | `false` (explicit access entries, see [Cluster Access](#cluster-access)) |
| Upgrade Policy | `STANDARD` (automatic upgrade at end of standard support) | `STANDARD` (automatic upgrade at end of standard support) |
| Bootstrap Self-managed Add-ons | `true` (default add-ons are adopted by `aws_eks_addon`) | `true` (default add-ons are adopted by `aws_eks_addon`) |
| Secrets Encryption | AWS-owned key (EKS default envelope encryption); no customer-managed KMS key | AWS-owned key (EKS default envelope encryption); no customer-managed KMS key |
| Cluster Logging | `api`, `audit`, `authenticator` | `api`, `audit`, `authenticator` |
| Log Group | `/aws/eks/petclinic-dev/cluster` | `/aws/eks/petclinic-prod/cluster` |
| Log Retention | 7 days (`log_retention_days`) | 30 days (`log_retention_days`) |
| Subnets | Public (AZ a + b) | Public (AZ a + b) |

Version, AMI and upgrade policy: [ADR-0013](#adr-index). Endpoint, access and encryption posture: [ADR-0014](#adr-index). Log retention (7 days dev, 30 days prod) was confirmed by the project owner on 2026-11-23 and mirrors the Loki retention in the backlog; it is a variable and can be changed per environment.

### Cluster IAM Role

| Item | Value |
|------|-------|
| Role name | `petclinic-{env}-eks-cluster-role` |
| Trust principal | `eks.amazonaws.com` (`sts:AssumeRole`) |
| Policy | `AmazonEKSClusterPolicy` (AWS Managed) |

### OIDC Provider

Created from EKS cluster identity issuer URL (`aws_iam_openid_connect_provider`, client ID `sts.amazonaws.com`, no thumbprint list; AWS provider 5.x allows omitting it). Required for IRSA (IAM Roles for Service Accounts).

### Managed Node Group

| Parameter | Dev | Prod |
|-----------|-----|------|
| Node Group Name | `petclinic-dev-nodes` | `petclinic-prod-nodes` |
| Instance Types | `["t4g.small"]` | `["t4g.small"]` |
| Architecture | ARM64 (Graviton) | ARM64 (Graviton) |
| Capacity Type | `ON_DEMAND` (free trial until 2026-12-31) | `ON_DEMAND` (free trial until 2026-12-31) |
| Min Size | 2 | 2 |
| Max Size | 4 | 4 |
| Desired Size | 2 | 2 |
| Disk Size | 20 GB (root volume, gp3, encrypted, set in the launch template) | 20 GB (root volume, gp3, encrypted, set in the launch template) |
| AMI Type | `AL2023_ARM_64_STANDARD` | `AL2023_ARM_64_STANDARD` |
| Launch Template | Required: attaches the Terraform node SG (see [Node Security Group Requirement](#node-security-group-requirement)) | Required: attaches the Terraform node SG |
| IMDS | IMDSv2 required; hop limit `node_imds_hop_limit`, default `1` | IMDSv2 required; hop limit `node_imds_hop_limit`, default `1` |
| Node Labels | `environment`, `managed-by` | `environment`, `managed-by` |

> **Cost note:** t4g.small instances (2 vCPU, 2 GiB) are eligible for the AWS Graviton free trial: AWS states "free for up to 750 hours / month until Dec 31st 2026" ([aws.amazon.com/ec2/instance-types/t4](https://aws.amazon.com/ec2/instance-types/t4/), checked 2026-11-23). 750 hours is about one instance running continuously (744 hours in a 31-day month). If the hours are pooled across instances (not confirmed here; check the AWS FAQ), the trial covers about one node, not the four nodes of two environments. It ends on 2026-12-31. The EKS control plane is not covered by the trial. Both dev and prod use identical sizing — this is a cost optimization for a learning project. In production, you would use larger instances (e.g., m7g.xlarge). Students should understand this trade-off.

### Node IAM Role Policies

| Item | Value |
|------|-------|
| Role name | `petclinic-{env}-eks-node-role` |
| Trust principal | `ec2.amazonaws.com` (`sts:AssumeRole`) |

| Policy | Type |
|--------|------|
| `AmazonEKSWorkerNodePolicy` | AWS Managed |
| `AmazonEKS_CNI_Policy` | AWS Managed |
| `AmazonEC2ContainerRegistryReadOnly` | AWS Managed |

### EKS Managed Add-ons

| Add-on | Purpose | IRSA Required |
|--------|---------|---------------|
| `coredns` | Cluster DNS | No |
| `kube-proxy` | Network proxy | No |
| `vpc-cni` | Pod networking | No |
| `aws-ebs-csi-driver` | EBS PersistentVolumes (Prometheus, Grafana) | Yes (`AmazonEBSCSIDriverPolicy`) |
| `metrics-server` (community add-on) | Resource metrics for `kubectl top` and HPA (PETPLAT-72) | No |

Add-on versions are pinned (not `latest`) in the `addon_versions` input; pinned versions are specific to the cluster Kubernetes version. Resolve conflicts strategy: `OVERWRITE` for initial setup (`resolve_conflicts_on_create`). The module also uses `OVERWRITE` for `resolve_conflicts_on_update`, so a later version change overwrites hand-made changes to an add-on; whether updates should use another strategy after the initial setup is an open decision.

| Add-on | Pinned version for Kubernetes 1.36 | Source |
|--------|------------------------------------|--------|
| `vpc-cni` | `v1.23.2-eksbuild.12` | AWS documentation, "Amazon VPC CNI versions" table (checked 2026-11-23) |
| `kube-proxy` | `v1.36.0-eksbuild.65` | AWS documentation, "kube-proxy versions" table (checked 2026-11-23) |
| `coredns` | `v1.14.7-eksbuild.35` | AWS documentation, "CoreDNS versions" table (checked 2026-11-23) |
| `metrics-server` | `v0.9.1-eksbuild.4` | `DescribeAddonVersions` API, AWS default for 1.36 (checked 2026-12-17) |
| `aws-ebs-csi-driver` | **Not pinned: required input, no default** | AWS does not publish this version per Kubernetes version in its documentation. Look it up with `aws eks describe-addon-versions --addon-name aws-ebs-csi-driver --kubernetes-version 1.36` |

The three defaults come from the "latest version" tables in the AWS documentation. They have **not** been confirmed with the `DescribeAddonVersions` API: the `petclinic-bootstrap` profile is denied `eks:DescribeAddonVersions`. An invalid version fails at apply time (the add-on call is rejected). A valid but unintended version (for example an older build) would install without error, so review the plan before applying.

`metrics-server` is requested at 50m CPU and 128Mi memory, with a 512Mi memory limit, set through the add-on configuration (`resources`). The replica count is the add-on default (2). Its version default applies to dev and prod; override it with `addon_versions.metrics_server`.

The `kube-proxy` pin must start with `v<cluster_version>.` (checked by a precondition on the add-on). Consequently a Kubernetes version upgrade changes `cluster_version` and `addon_versions.kube_proxy` **together in one plan**: a plan that changes only one of them is refused. Terraform orders the add-on after the cluster upgrade because the add-on depends on the cluster. Upgrade procedure: [`docs/runbook.md`](runbook.md).

The cluster is created with `bootstrap_self_managed_addons = true`, so EKS installs the default `vpc-cni`, `kube-proxy` and `coredns` add-ons itself. The `aws_eks_addon` resources (PETPLAT-84) adopt them with `OVERWRITE`. This setting is fixed at cluster creation; do not change it on an existing cluster.

Creation order: `vpc-cni` and `kube-proxy` first (nodes need them to become Ready), then the managed node group, then `coredns`, `aws-ebs-csi-driver` and `metrics-server` (they run pods and stay degraded until nodes exist). `vpc-cni` uses the node role's `AmazonEKS_CNI_Policy` (no IRSA, as in the table above). The order is expressed with `depends_on` and cannot be seen by `terraform test`; check it with `terraform -chdir=terraform/modules/eks graph` (each `A -> B` edge means A depends on B) and confirm during the dev deployment.

Creation waits for each add-on to become `ACTIVE`. In AWS provider 5.100.0 a `DEGRADED` add-on is treated as still pending, not as a failure, and the create and update timeouts default to 20 minutes (provider source, `internal/service/eks/addon.go`, tag v5.100.0). An add-on that stays degraded, for example because its pods cannot be scheduled for lack of capacity, ends in a timeout error.

The EBS CSI role is `petclinic-{env}-ebs-csi-role`, created in the EKS module (PETPLAT-84). Its trust policy allows only `sts:AssumeRoleWithWebIdentity` from the cluster's OIDC provider for the service account `system:serviceaccount:kube-system:ebs-csi-controller-sa` and audience `sts.amazonaws.com` (the IRSA template below). It has `AmazonEBSCSIDriverPolicy` attached, as the spec and PETPLAT-84 require. AWS also offers `AmazonEBSCSIDriverPolicyV2` (tag-based scoping) and `AmazonEBSCSIDriverEKSClusterScopedPolicy`; changing policy is an open decision, not part of PETPLAT-84.

IMDS hop limit: AWS documents that the EBS CSI node plugin must be able to reach the instance metadata service for the node-allocatable feature (enabled by default on EKS 1.34 and later, EBS CSI driver 1.46.0 and later; source: [AWS Storage Blog](https://aws.amazon.com/blogs/storage/improve-kubernetes-pod-scheduling-accuracy-using-amazon-ebs/)). Whether the node DaemonSet runs with host networking, which would make the hop limit irrelevant, was not verified. The default `node_imds_hop_limit = 1` is kept: there is no evidence that it breaks the driver. Verify it in dev (commands in ADR-0014) and raise the hop limit to 2 only if that verification fails; that change replaces every node, one at a time.

### Node Security Group Requirement

*Approved implementation requirement (ADR-0012, confirmed 2026-11-23). It implements the existing PETPLAT-12 criterion "Cluster security group attached" and PETPLAT-13 criterion "Node security group attached"; the Jira backlog is unchanged.*

With ALB `target-type: ip`, the ALB reaches pods on their ENIs, and pod ENIs inherit the node's security groups. The Terraform security-group rules (ALB to pods on TCP 8080, RDS 3306 from nodes) therefore only work if the nodes actually carry the Terraform `eks_node` SG.

| Requirement | Detail |
|-------------|--------|
| Node group SG | The managed node group MUST attach `module.vpc.eks_node_sg_id`. EKS managed node groups do not accept a security group directly, so use an `aws_launch_template` with `vpc_security_group_ids = [eks_node_sg_id]` and reference it from `aws_eks_node_group` |
| Cluster additional SG | Pass `module.vpc.eks_cluster_sg_id` in the cluster's `vpc_config.security_group_ids` so the control plane ENIs carry the cluster SG that the node SG trusts |
| Launch template settings | Must also carry the settings the spec requires for the node group: root volume 20 GB gp3 with encryption (so the node group's own `disk_size` argument is not used), IMDSv2 required with hop limit `node_imds_hop_limit` (default `1`), and tags (`Project`, `Environment`, `ManagedBy`) via `tag_specifications` for instances and volumes. The AMI is selected by `ami_type = AL2023_ARM_64_STANDARD` on the node group; the launch template sets no `image_id` |
| Verification | After apply, confirm a pod ENI lists the `eks_node` SG, and that the ALB target group reports `healthy` targets on port 8080 |

### Cluster Access

Decisions are recorded in [ADR-0014](#adr-index).

| Setting | Value |
|---------|-------|
| API endpoint | Public and private access both enabled. Nodes reach the API through the cluster network interfaces (private path), which the cluster SG rule `443 from EKS Node SG` covers |
| Public access CIDRs | Variable `public_access_cidrs`: no default; an empty list and `0.0.0.0/0` are rejected. Set per environment in the git-ignored `terraform.tfvars` to the operator CIDR. **Unresolved:** the operator CIDR is not yet known; it is set at deployment preparation |
| Authentication mode | `API_AND_CONFIG_MAP` |
| Cluster creator admin | `bootstrap_cluster_creator_admin_permissions = false`. Administrators are explicit `aws_eks_access_entry` plus `aws_eks_access_policy_association` resources |
| Administrator entries | Variable `access_entries` (map of `principal_arn` and policy; default policy `arn:aws:eks::aws:cluster-access-policy/AmazonEKSClusterAdminPolicy`, cluster scope). At least one entry must use `AmazonEKSClusterAdminPolicy` (enforced by variable validation), so a cluster cannot be created without an administrator. Allowed policies: `AmazonEKSClusterAdminPolicy`, `AmazonEKSAdminPolicy`, `AmazonEKSEditPolicy`, `AmazonEKSViewPolicy`. A principal can appear in only one entry |
| Principal ARN | An IAM role or IAM user ARN, never an assumed-role session ARN. The administrator ARN is supplied through `terraform.tfvars`; it is intentionally not recorded in this document or in code. **Unresolved:** the administrator principal ARN has not yet been confirmed by the project owner |
| Node role | Managed node groups receive their node access entry from EKS automatically; no explicit entry is needed |
| Kubeconfig | Module output `kubeconfig_command`: `aws eks update-kubeconfig --name petclinic-{env} --region eu-central-1` |
| Operations | Adding, removing and recovering access, and operator CIDR changes: [`docs/runbook.md`](runbook.md) (PETPLAT-14) |

---

## ECR Container Registry

### Repository Configuration

| Parameter | Dev | Prod |
|-----------|-----|------|
| Registry Type | ECR Private | ECR Private |
| Terraform Resource | `aws_ecr_repository` | `aws_ecr_repository` |
| Region | `eu-central-1` (same as infra) | `eu-central-1` |
| Tag Mutability | `MUTABLE` | `IMMUTABLE` |
| Image Scanning | Scan-on-push enabled | Scan-on-push enabled |
| Encryption | AES256 (default) | AES256 (default) |

### Repositories (8 per environment)

| Repository Name | Service | Image URI Pattern |
|-----------------|---------|-------------------|
| `petclinic-{env}/config-server` | Config Server | `{account}.dkr.ecr.eu-central-1.amazonaws.com/petclinic-{env}/config-server:{tag}` |
| `petclinic-{env}/discovery-server` | Discovery Server | `{account}.dkr.ecr.eu-central-1.amazonaws.com/petclinic-{env}/discovery-server:{tag}` |
| `petclinic-{env}/api-gateway` | API Gateway | `{account}.dkr.ecr.eu-central-1.amazonaws.com/petclinic-{env}/api-gateway:{tag}` |
| `petclinic-{env}/customers-service` | Customers Service | `{account}.dkr.ecr.eu-central-1.amazonaws.com/petclinic-{env}/customers-service:{tag}` |
| `petclinic-{env}/visits-service` | Visits Service | `{account}.dkr.ecr.eu-central-1.amazonaws.com/petclinic-{env}/visits-service:{tag}` |
| `petclinic-{env}/vets-service` | Vets Service | `{account}.dkr.ecr.eu-central-1.amazonaws.com/petclinic-{env}/vets-service:{tag}` |
| `petclinic-{env}/genai-service` | GenAI Service | `{account}.dkr.ecr.eu-central-1.amazonaws.com/petclinic-{env}/genai-service:{tag}` |
| `petclinic-{env}/admin-server` | Admin Server | `{account}.dkr.ecr.eu-central-1.amazonaws.com/petclinic-{env}/admin-server:{tag}` |

### ECR Authentication

```bash
# Login (same region as infra)
aws ecr get-login-password --region eu-central-1 | docker login --username AWS --password-stdin {account}.dkr.ecr.eu-central-1.amazonaws.com

# Push
docker push {account}.dkr.ecr.eu-central-1.amazonaws.com/petclinic-{env}/{service}:{tag}
```

### Image Tag Strategy

| Context | Tag Format | Example |
|---------|------------|---------|
| CI/CD builds | Short commit SHA (7 chars) | `a1b2c3d` |
| Initial manual push | Application commit short SHA (7 chars), same as CI | `e8b747a` |
| Never used | `latest` | — |

### Lifecycle Policies

```json
{
  "rules": [
    {
      "rulePriority": 1,
      "description": "Expire untagged images after 7 days",
      "selection": {
        "tagStatus": "untagged",
        "countType": "sinceImagePushed",
        "countUnit": "days",
        "countNumber": 7
      },
      "action": { "type": "expire" }
    },
    {
      "rulePriority": 2,
      "description": "Keep only the newest 10 tagged images",
      "selection": {
        "tagStatus": "tagged",
        "tagPatternList": ["*"],
        "countType": "imageCountMoreThan",
        "countNumber": 10
      },
      "action": { "type": "expire" }
    }
  ]
}
```

Rule priorities are evaluated lowest first. Rule 1 expires untagged images 7 days after push. Rule 2 applies only to tagged images (`tagPatternList: ["*"]` matches every tag), so untagged images never use up the 10 retained slots. Once more than 10 tagged images exist, the oldest tagged images expire, including long-lived tags in prod; keep prod tags you need to roll back to within the newest 10. The values are the module defaults (`untagged_expiry_days`, `max_image_count`) and are the same in dev and prod.

### Cost

ECR Private: 500 MB free tier, then $0.10/GB/month. With 8 services at ~200 MB each, total storage is ~8-10 GB = **~$1/month** beyond free tier. Negligible cost that buys production-correct patterns: private images, lifecycle policies, scan-on-push, tag immutability.

---

## RDS Database

### Instance Configuration

| Parameter | Dev | Prod |
|-----------|-----|------|
| Engine | MySQL 8.0 | MySQL 8.0 |
| Instance Class | `db.t4g.micro` | `db.t4g.micro` |
| Multi-AZ | `false` | `false` (single-AZ, cost optimization for learning) |
| Allocated Storage | 20 GB | 20 GB |
| Max Allocated Storage (autoscaling) | 20 GB | 100 GB |
| Storage Type | `gp2` | `gp2` |
| Storage Encrypted | `true` (AWS default KMS key) | `true` (AWS default KMS key) |
| Backup Retention | 7 days | 30 days |
| Skip Final Snapshot | `true` | `false` |
| Deletion Protection | `false` | `true` |

> **Cost note:** db.t4g.micro (2 vCPU, 1 GiB) is AWS RDS free tier eligible (750 hrs/month for 12 months, 20 GB gp2 storage). Both dev and prod use identical instance sizing and Single-AZ — this is a cost optimization for a learning project. Prod differs from dev in data protection: 30-day backups, a final snapshot on deletion, deletion protection, and storage autoscaling up to 100 GB (see [ADR-0015](adr/0015-rds-backup-and-storage-deviations.md)). A larger production deployment would also use db.r7g.large or higher, Multi-AZ and gp3 storage. Students should understand these implications.
| DB Identifier | `petclinic-dev-mysql` | `petclinic-prod-mysql` |
| Master Username | `petclinic` | `petclinic` |
| Master Password | Generated via `random_password` | Generated via `random_password` |

### Parameter Group

| Parameter | Value | Purpose |
|-----------|-------|---------|
| `character_set_server` | `utf8mb4` | Full Unicode support |
| `collation_server` | `utf8mb4_unicode_ci` | Unicode collation |

### Database Schema

All three database services use a shared `petclinic` database. Each service's schema.sql begins with `CREATE DATABASE IF NOT EXISTS petclinic; USE petclinic;`.

#### Tables (7 total across 3 services)

**Customers Service** — 3 tables:

| Table | Columns | Foreign Keys |
|-------|---------|-------------|
| `types` | `id` (PK, AUTO_INCREMENT), `name` | None |
| `owners` | `id` (PK), `first_name`, `last_name`, `address`, `city`, `telephone` | None |
| `pets` | `id` (PK), `name`, `birth_date`, `type_id`, `owner_id` | `owner_id` → `owners(id)`, `type_id` → `types(id)` |

**Vets Service** — 3 tables:

| Table | Columns | Foreign Keys |
|-------|---------|-------------|
| `vets` | `id` (PK, AUTO_INCREMENT), `first_name`, `last_name` | None |
| `specialties` | `id` (PK), `name` | None |
| `vet_specialties` | `vet_id`, `specialty_id` | `vet_id` → `vets(id)`, `specialty_id` → `specialties(id)` |

**Visits Service** — 1 table:

| Table | Columns | Foreign Keys |
|-------|---------|-------------|
| `visits` | `id` (PK, AUTO_INCREMENT), `pet_id`, `visit_date`, `description` | `pet_id` → `pets(id)` |

#### Schema Initialization Order

**Critical:** The `visits` table has `FOREIGN KEY (pet_id) REFERENCES pets(id)`, which is in the customers service schema. Initialization order:

1. **Customers Service** schema — creates `types`, `owners`, `pets`
2. **Vets Service** schema — creates `vets`, `specialties`, `vet_specialties` (independent)
3. **Visits Service** schema — creates `visits` (depends on `pets` from step 1)

**Strategy:** Let Spring Boot auto-initialize schemas on first startup with `spring.sql.init.mode=always` and `mysql` profile. The init order is enforced by deploying customers-service before visits-service.

### Connection String Format

```
jdbc:mysql://{rds-endpoint}:3306/petclinic
```

Example: `jdbc:mysql://petclinic-dev-mysql.abc123.eu-central-1.rds.amazonaws.com:3306/petclinic`

---

## Secrets Management

### Why AWS Secrets Manager

AWS Secrets Manager is purpose-built for storing secrets (database credentials, API keys). It provides built-in rotation, cross-account access, and fine-grained IAM policies. At $0.40/secret/month (~$1.20/month for 3 secrets), the cost is minimal and teaches students the industry-standard approach.

### Secrets

| Secret Name | Type | Content | Created By |
|-------------|------|---------|------------|
| `petclinic/{env}/rds-credentials` | JSON (`{"username":"...","password":"..."}`) | RDS master credentials | RDS module (PETPLAT-23) |
| `petclinic/{env}/openai-api-key` | Plaintext | OpenAI API key value | Secrets module (PETPLAT-33) |

> **Note:** Secret names use forward-slash convention (`petclinic/{env}/...`). All secrets are encrypted with the default AWS KMS key (`aws/secretsmanager`).

RDS credentials are created by the RDS module with `random_password` (16+ chars, special characters) and stored as a JSON object. The secrets module handles non-RDS secrets only.

### External Secrets Operator (ESO)

| Parameter | Value |
|-----------|-------|
| Installation | kubectl apply (CRDs + controller) |
| Namespace | `external-secrets` |
| Store Type | `ClusterSecretStore` |
| Provider | AWS Secrets Manager |
| Auth | IRSA (see [IRSA Roles](#irsa-roles)) |

### ClusterSecretStore Configuration

```yaml
apiVersion: external-secrets.io/v1beta1
kind: ClusterSecretStore
metadata:
  name: aws-secrets-manager
spec:
  provider:
    aws:
      service: SecretsManager
      region: eu-central-1
      auth:
        jwt:
          serviceAccountRef:
            name: external-secrets-sa
            namespace: external-secrets
```

### ExternalSecret Manifests

**RDS Credentials** (`k8s/base/external-secrets/rds-credentials.yaml`):

| Field | Value |
|-------|-------|
| `secretStoreRef.name` | `aws-secrets-manager` |
| `secretStoreRef.kind` | `ClusterSecretStore` |
| `refreshInterval` | `1h` |
| `target.name` | `rds-credentials` |
| `data[0].secretKey` | `username` |
| `data[0].remoteRef.key` | `petclinic/{env}/rds-credentials` |
| `data[0].remoteRef.property` | `username` |
| `data[1].secretKey` | `password` |
| `data[1].remoteRef.key` | `petclinic/{env}/rds-credentials` |
| `data[1].remoteRef.property` | `password` |

**OpenAI API Key** (`k8s/base/external-secrets/openai-api-key.yaml`):

| Field | Value |
|-------|-------|
| `refreshInterval` | `1h` |
| `target.name` | `openai-api-key` |
| `data[0].secretKey` | `OPENAI_API_KEY` |
| `data[0].remoteRef.key` | `petclinic/{env}/openai-api-key` |

---

## DNS and Ingress

### ACM Certificate

| Parameter | Value |
|-----------|-------|
| Domain | `*.{domain}` (wildcard) |
| Validation Method | DNS (Route 53) |
| Region | `eu-central-1` (same as ALB) |

### Route 53

| Parameter | Value |
|-----------|-------|
| Hosted Zone | `{domain}` (provided as variable) |
| Dev Record | `petclinic-dev.{domain}` → ALB (A record, alias) |
| Prod Record | `petclinic.{domain}` → ALB (A record, alias) |

### AWS Load Balancer Controller

| Parameter | Value |
|-----------|-------|
| Installation | Helm chart (`aws-load-balancer-controller` from `eks.amazonaws.com/charts`) |
| Namespace | `kube-system` |
| Auth | IRSA (see [IRSA Roles](#irsa-roles)) |
| IngressClass | `alb` |

### Ingress Resource Annotations

```yaml
kubernetes.io/ingress.class: alb
alb.ingress.kubernetes.io/scheme: internet-facing
alb.ingress.kubernetes.io/target-type: ip
alb.ingress.kubernetes.io/security-groups: "{alb-sg-id}"   # Terraform output alb_sg_id (ADR-0012)
alb.ingress.kubernetes.io/manage-backend-security-group-rules: "false"
alb.ingress.kubernetes.io/certificate-arn: "{acm-certificate-arn}"
alb.ingress.kubernetes.io/listen-ports: '[{"HTTP": 80}, {"HTTPS": 443}]'
alb.ingress.kubernetes.io/ssl-redirect: "443"
alb.ingress.kubernetes.io/healthcheck-path: /actuator/health
alb.ingress.kubernetes.io/healthcheck-port: "8080"
```

### Ingress Routing

| Path | Backend Service | Port |
|------|-----------------|------|
| `/` | `api-gateway` | 8080 |

All routing to backend services is handled by the API Gateway (Spring Cloud Gateway), not by the ALB Ingress.

With `target-type: ip` the ALB registers pod IPs and sends traffic and health checks straight to container port 8080. All Services are ClusterIP; there are no NodePort Services.

---

## Application Services

### Service Inventory

| Service | Spring Name | Port | MySQL | Config Server | Discovery | Startup Order |
|---------|-------------|------|-------|---------------|-----------|---------------|
| Config Server | `config-server` | 8888 | No | Self (Git backend) | No | 1st (must be healthy first) |
| Discovery Server | `discovery-server` | 8761 | No | Yes | Self (Eureka) | 2nd (depends on Config) |
| API Gateway | `api-gateway` | 8080 | No | Yes | Yes | 3rd+ |
| Customers Service | `customers-service` | 8081 | Yes | Yes | Yes | 3rd+ (before Visits) |
| Visits Service | `visits-service` | 8082 | Yes | Yes | Yes | After Customers (FK dependency) |
| Vets Service | `vets-service` | 8083 | Yes | Yes | Yes | 3rd+ |
| GenAI Service | `genai-service` | 8084 | Optional | Yes | Yes | 3rd+ |
| Admin Server | `admin-server` | 9090 | No | Yes | Yes | 3rd+ (Spring Boot Admin 3.4.1) |

### Spring Profiles

| Profile | Purpose | When Active |
|---------|---------|-------------|
| `docker` | Changes Config Server URL from `localhost` to `config-server` (Docker DNS) | Set in Dockerfile: `SPRING_PROFILES_ACTIVE=docker` |
| `mysql` | Switches from HSQLDB to MySQL | Added for RDS-backed services: `SPRING_PROFILES_ACTIVE=docker,mysql` |
| `production` | Default active profile for vets-service and genai-service. **Required for vets-service Caffeine cache** — the `CacheConfig` class is gated on `@Profile("production")` so caching only works when this profile is active. | Set in application.yml |
| `chaos-monkey` | Chaos engineering (latency, exceptions) | Optional, testing only |
| `native` | Config Server uses local filesystem instead of Git repo | Config Server only, requires `GIT_REPO` env var |

### Config Server Details

| Parameter | Value |
|-----------|-------|
| Git URI | `https://github.com/spring-petclinic/spring-petclinic-microservices-config` |
| Default Label (branch) | `main` |
| Config Import | All services use `optional:configserver:${CONFIG_SERVER_URL:http://localhost:8888/}` |
| Docker Profile Override | `configserver:http://config-server:8888` |

### API Gateway Routes

| Route ID | Path | Target | Filters |
|----------|------|--------|---------|
| `vets-service` | `/api/vet/**` | `lb://vets-service` | `StripPrefix=2` |
| `visits-service` | `/api/visit/**` | `lb://visits-service` | `StripPrefix=2` |
| `customers-service` | `/api/customer/**` | `lb://customers-service` | `StripPrefix=2` |
| `genai-service` | `/api/genai/**` | `lb://genai-service` | `StripPrefix=2`, CircuitBreaker |

Default filters on all routes: `CircuitBreaker` (with `/fallback` URI), `Retry` (1 retry on `SERVICE_UNAVAILABLE`). Resilience4j `TimeLimiter` is configured with a 10-second timeout.

The API Gateway also serves an **AngularJS frontend** (static files: AngularJS 1.8.3, Bootstrap 5.3.3, Font Awesome 4.7.0) — this is the only user-facing service. All backend service API calls go through the gateway routes above.

### GenAI Service Configuration

| Parameter | Value |
|-----------|-------|
| AI Provider | OpenAI (default) |
| Model | `gpt-4o-mini` |
| Temperature | 0.7 |
| Spring AI Version | `2.0.0-M1` (milestone release) |
| API Key Env Var | `OPENAI_API_KEY` (defaults to `demo` if not set) |
| Alternate Provider | Azure OpenAI (`AZURE_OPENAI_KEY`, `AZURE_OPENAI_ENDPOINT`) |
| Application Type | Reactive (WebFlux) |
| Database | Has JPA + MySQL dependencies but no schema files. Includes `vectorstore.json` (124KB pre-populated vet embeddings for RAG) |
| Config Import Extra | Also imports `optional:classpath:/creds.yaml` (not present by default, used for local credential overrides) |

---

## Kubernetes Manifests

> **Scope:** Namespaces, labels, probes, resources, environment variables, init containers and the SecurityContext below still describe what each service must have; the Helm chart renders them. The plain-manifest file layout under `k8s/base/` and the Kustomize overlays are historical design (Dev is deployed with Argo CD and Helm; see [GitOps with ArgoCD](#gitops-with-argocd)).

### Namespaces

| Namespace | Environment | PSA Labels |
|-----------|-------------|------------|
| `petclinic-dev` | Dev | `pod-security.kubernetes.io/enforce: baseline`, `pod-security.kubernetes.io/warn: restricted` |
| `petclinic-prod` | Prod | `pod-security.kubernetes.io/enforce: baseline`, `pod-security.kubernetes.io/warn: restricted` |

### Standard Labels (All Resources)

```yaml
app.kubernetes.io/name: "{service-name}"
app.kubernetes.io/part-of: petclinic
app.kubernetes.io/managed-by: Helm
app.kubernetes.io/component: "{server|service|gateway|admin}"
```

### Health Probes (All Services)

| Probe | Path | Port | Period | Timeout | Failure Threshold |
|-------|------|------|--------|---------|-------------------|
| Startup | `/actuator/health` | Service port | 10s | 5s | 30 (allows up to 5 min) |
| Readiness | `/actuator/health/readiness` | Service port | 10s | 5s | 3 |
| Liveness | `/actuator/health/liveness` | Service port | 15s | 5s | 3 |

The startupProbe runs first and disables readiness and liveness checks until Spring Boot has fully initialized. Once startup passes, readiness and liveness take over. Config Server uses `/actuator/health` for all three probes.

### Resource Requests and Limits

| Service | CPU Request | CPU Limit | Memory Request | Memory Limit |
|---------|-------------|-----------|----------------|--------------|
| config-server | 100m | 500m | 128Mi | 512Mi |
| discovery-server | 100m | 500m | 128Mi | 512Mi |
| api-gateway | 200m | 1000m | 128Mi | 512Mi |
| customers-service | 100m | 500m | 128Mi | 512Mi |
| visits-service | 100m | 500m | 128Mi | 512Mi |
| vets-service | 100m | 500m | 128Mi | 512Mi |
| genai-service | 100m | 500m | 128Mi | 512Mi |
| admin-server | 100m | 500m | 128Mi | 512Mi |

API Gateway gets higher CPU (200m/1000m) because it handles all incoming traffic routing. Memory requests are set to 128Mi (with 512Mi limit) to fit on t4g.small nodes (2 GiB RAM). Spring Boot services idle around 200-300 MiB — the 512Mi limit provides headroom for spikes.

### Environment Variables per Service

**All services:**

| Variable | Value | Source |
|----------|-------|--------|
| `SPRING_PROFILES_ACTIVE` | `docker` (non-DB) or `docker,mysql` (DB services) | Deployment spec |
| `CONFIG_SERVER_URL` | `http://config-server:8888` | ConfigMap |

**DB services (customers, visits, vets) — additional:**

| Variable | Value | Source |
|----------|-------|--------|
| `SPRING_DATASOURCE_URL` | `jdbc:mysql://{rds-endpoint}:3306/petclinic` | ConfigMap |
| `SPRING_DATASOURCE_USERNAME` | From secret | K8s Secret (ESO) |
| `SPRING_DATASOURCE_PASSWORD` | From secret | K8s Secret (ESO) |

**GenAI service — additional:**

| Variable | Value | Source |
|----------|-------|--------|
| `OPENAI_API_KEY` | From secret | K8s Secret (ESO) |

### Init Containers (Startup Order Enforcement)

Services that depend on Config Server use an init container that waits for Config Server to be healthy:

```yaml
initContainers:
  - name: wait-for-config-server
    image: busybox:1.36
    command: ['sh', '-c', 'until wget -qO- http://config-server:8888/actuator/health; do sleep 5; done']
```

Services that depend on Discovery Server (all except Config Server) add a second init container:

```yaml
  - name: wait-for-discovery-server
    image: busybox:1.36
    command: ['sh', '-c', 'until wget -qO- http://discovery-server:8761/actuator/health; do sleep 5; done']
```

### SecurityContext (All Deployments)

```yaml
securityContext:
  runAsNonRoot: true
  runAsUser: 1000
  fsGroup: 1000
containers:
  - securityContext:
      allowPrivilegeEscalation: false
      capabilities:
        drop: ["ALL"]
      readOnlyRootFilesystem: false  # Spring Boot needs /tmp for file uploads and caching
```

### Manifest File Structure

> Describes the plain-manifest layout under `k8s/base/`, the original Kustomize design (historical for Dev). The Helm chart renders the equivalent resources from `helm/petclinic-service/templates/`.

Each service directory contains:

| File | Content |
|------|---------|
| `deployment.yaml` | Deployment with probes, resources, env vars, init containers |
| `service.yaml` | ClusterIP Service exposing the service port |
| `configmap.yaml` | Environment-specific configuration (URLs, non-secret settings) |
| `serviceaccount.yaml` | ServiceAccount (annotated with IRSA role ARN where needed) |

---

## Kubernetes Overlays

> **Status:** Dev is **not** deployed from these Kustomize overlays. It is deployed and managed through Argo CD from the Helm chart (see [GitOps with ArgoCD](#gitops-with-argocd)); seven of the eight Dev applications are Synced and Healthy, and `genai-service-dev` is OutOfSync / Missing because the `openai-api-key` secret is not configured. The overlay sections below are the **original design, retained as historical reference**; the current per-environment values are in `helm-values/dev.yaml` and `helm-values/prod.yaml` (see [Helm Values Structure](#helm-values-structure-replaces-kustomize-overlays)). Prod manifests are prepared but not applied, and nothing is deployed to Prod.

### Dev Overlay (`k8s/overlays/dev/`) (historical design)

| Parameter | Value |
|-----------|-------|
| Namespace | `petclinic-dev` |
| Replicas (all services) | 1 |
| Image Tag | Commit SHA, as designed for the overlay. In the current Helm setup the tag is `image.tag` in `helm-values/{service}.yaml` |

### Prod Overlay (`k8s/overlays/prod/`) (design, not deployed)

| Service | Replicas | Notes |
|---------|----------|-------|
| config-server | 2 | HA for config distribution |
| discovery-server | 2 | HA for service registry |
| api-gateway | 2 | HA, public-facing entry point |
| customers-service | 2 | HA |
| visits-service | 2 | HA |
| vets-service | 2 | HA |
| genai-service | 1 | Lower priority, cost saving |
| admin-server | 1 | Monitoring tool, single replica sufficient |

### Horizontal Pod Autoscaler (Prod only)

| Service | Min | Max | CPU Target |
|---------|-----|-----|------------|
| api-gateway | 2 | 6 | 70% |
| customers-service | 2 | 4 | 70% |
| visits-service | 2 | 4 | 70% |
| vets-service | 2 | 4 | 70% |
| genai-service | 1 | 3 | 70% |

HPA requires Metrics Server to be installed (PETPLAT-72).

### Pod Disruption Budgets (Prod only)

| Service | minAvailable |
|---------|-------------|
| config-server | 1 |
| discovery-server | 1 |
| api-gateway | 1 |
| customers-service | 1 |
| visits-service | 1 |
| vets-service | 1 |

### Resource Quotas

| Parameter | Dev | Prod |
|-----------|-----|------|
| Max CPU | 4 | 4 |
| Max Memory | 4Gi | 4Gi |
| Max Pods | 30 | 30 |

### Helm Values Structure (replaces Kustomize overlays)

Environment-specific configuration is managed via Helm values files in `helm-values/`:
- `helm-values/dev.yaml` — dev overrides (replicas=1, no HPA, no PDB)
- `helm-values/prod.yaml` — prod overrides (replicas=2, HPA enabled, PDB enabled)
- Per-service files hold service-specific config (ports, env vars, init containers)
- ArgoCD merges service + environment values when deploying

> **Note:** The `k8s/overlays/` directory remains for namespace manifests and external-secrets CRs that are not Helm-managed. See [Helm Charts](#helm-charts) for the full chart structure.

---

## CI/CD Pipeline

### Architecture: CI + GitOps

GitHub Actions handles **CI only** (build, test, push images). **ArgoCD handles CD** (deployment to EKS). The separation is:

| Concern | Tool | How |
|---------|------|-----|
| Build & Push images | GitHub Actions | `build-push.yml` — builds ARM64 images, pushes to ECR |
| Update image tags | GitHub Actions | `update-image-tags.yml` — commits new tag to `helm-values/` |
| Deploy to Kubernetes | ArgoCD | Watches Git, detects tag changes, syncs Helm releases |

### Workflows

| Workflow | File | Trigger | What it does |
|----------|------|---------|--------------|
| Build & Push | `.github/workflows/build-push.yml` | Push to `main` | Build ARM64 images, Trivy scan, push to ECR |
| Update Image Tags | `.github/workflows/update-image-tags.yml` | After build-push succeeds | Commits new image tag to `helm-values/` → ArgoCD picks up |

> **No deploy workflows.** ArgoCD watches the Git repo for changes to `helm-values/` and automatically syncs (dev) or waits for manual approval (prod).

### Reusable Components (PETPLAT-53)

Common steps are extracted into two reusable components, one per repository:

| Component | Repository | File | Used by |
|-----------|------------|------|---------|
| ECR authentication | Application | `.github/actions/ecr-login/action.yml` | `.github/workflows/build-push.yml` (a step of the build job) |
| Image tag update | Platform | `.github/workflows/update-tags.yml` | `.github/workflows/update-image-tags.yml` (calls it with `uses: ./.github/workflows/update-tags.yml`) |

- **`ecr-login`** is a **composite action** with inputs `role-to-assume` and `aws-region`. It performs the AWS OIDC role assumption (`aws-actions/configure-aws-credentials`) and the ECR login (`aws-actions/amazon-ecr-login`). The build job still grants `id-token: write` and passes the role ARN from the `AWS_ROLE_ARN` secret.
- **`update-tags.yml`** is a **reusable workflow** (`workflow_call`) with the string inputs `sha` and `services`. It holds the payload validation, the yq tag update and the Git Data API commit described under [Update Image Tags Steps](#update-image-tags-steps-update-image-tagsyml). The caller `update-image-tags.yml` keeps the `repository_dispatch` trigger and the `concurrency` setting, grants `contents: write`, and passes `github.event.client_payload.sha` and `.services` as inputs.

**Why this differs from the original paths** (`.github/workflows/reusable/ecr-login.yml` and `.github/workflows/reusable/update-tags.yml` in the PETPLAT-53 backlog entry):
- GitHub supports reusable workflows only directly in `.github/workflows/`. Subdirectories such as `reusable/` are not supported, so `update-tags.yml` sits next to its caller.
- ECR login cannot be a reusable workflow. A reusable workflow runs as a separate job, so its Docker login would not be available to the build and push steps of the build job. A composite action runs as a step of the same job, so it can be shared.

**Status (historical, as recorded when the split was written; current status not re-verified here):** at that time the structure was written and checked statically only (YAML parsing, shell syntax, the tag-update logic compared with the version before the split), it had not run on GitHub, and whether the repository's action allowlist accepts the local composite action and the local reusable workflow is unverified. The backlog entry keeps its original wording.

### OIDC Federation (No Long-Lived Credentials)

| Parameter | Value |
|-----------|-------|
| OIDC Provider | `token.actions.githubusercontent.com` |
| Audience | `sts.amazonaws.com` |
| Subject Filter | `repo:{org}/{repo}:ref:refs/heads/main` |
| IAM Role | `petclinic-github-actions-role` |
| Permissions | ECR push only (`ecr:GetAuthorizationToken`, `ecr:BatchCheckLayerAvailability`, `ecr:PutImage`, `ecr:BatchGetImage`, layer upload actions; all but the login token limited to the 8 Dev repositories) — no S3, no DynamoDB (CI workflows do not run Terraform) |

### GitHub Secrets

| Secret Name | Purpose |
|-------------|---------|
| `AWS_ROLE_ARN` | OIDC role ARN for `aws-actions/configure-aws-credentials` (run through the `ecr-login` composite action) |
| `AWS_ACCOUNT_ID` | AWS account ID (for ECR registry URL) |
| `PLATFORM_REPO_TOKEN` | Token the build workflow uses to send the `app-image-built` `repository_dispatch` event to the platform repository |

- **The AWS region is not a secret.** `build-push.yml` sets `AWS_REGION: eu-central-1` as a workflow environment value and passes it to the `ecr-login` action.
- These three secrets are configured in the **application repository**. Their values have not been independently verified. Do not record them in the repository.
- The platform repository's tag-update workflows use only the built-in `GITHUB_TOKEN` and need no custom secret.

### Build Steps (build-push.yml)

1. Checkout application repo
2. Set up JDK 17
3. Set up Docker Buildx + QEMU (for ARM64 cross-compilation)
4. Configure AWS credentials (OIDC)
5. Login to ECR: `aws ecr get-login-password --region eu-central-1`
6. Maven build of the JARs only: `./mvnw clean install` (no `buildDocker` profile), then per service `docker buildx build --platform linux/arm64 --push` as in [Docker Build](#docker-build)
7. Trivy scan: fail on CRITICAL CVEs
8. Tag images with commit SHA (short, 7 chars): `${GITHUB_SHA::7}`
9. Push all 8 images to ECR

> **ARM cross-compilation:** GitHub Actions runners are x86_64. Building ARM64 images requires QEMU emulation via `docker/setup-qemu-action` and `docker/setup-buildx-action`. Build time increases from ~2 min to ~5 min per image, which is acceptable for a learning project.

### Update Image Tags Steps (update-image-tags.yml)

1. Checkout platform repo
2. Update image tag in `helm-values/{service}.yaml` — only for services in the `repository_dispatch` payload (not all 8 on every run)
3. Git commit + push: `"ci: update image tags to ${SHA} (${service-list})"`

ArgoCD detects the Git change and triggers sync automatically (dev) or queues for approval (prod).

### Image Tag Update Mechanism

```bash
# Update image tag only for services included in the repository_dispatch payload
SERVICES="${{ github.event.client_payload.services }}"  # e.g. "customers-service vets-service"
SHA="${{ github.event.client_payload.sha }}"

for service in ${SERVICES}; do
  yq -i ".image.tag = \"${SHA}\"" helm-values/${service}.yaml
done

# Commit and push
git add helm-values/
git commit -m "ci: update image tags to ${SHA} (${SERVICES})"
git push
```

> **Implementation status:** The snippet above illustrates the mechanism. The implemented workflow differs (`strenv(TAG)` instead of shell interpolation, payload validation, post-edit checks, a commit through the GitHub Git Data API) and the CI dispatch half of its end-to-end behaviour is not covered by the PETPLAT-116 test (which used manual tag commits; see [Verification (PETPLAT-116)](#verification-petplat-116)). See [Image Tag Update Mechanism (PETPLAT-87)](./dev-deployment-readiness.md#image-tag-update-mechanism-petplat-87).

---

## Observability

### Prometheus

| Parameter | Dev | Prod |
|-----------|-----|------|
| Namespace | `monitoring` | `monitoring` |
| Scrape Interval | 15s | 15s |
| Evaluation Interval | 15s | 15s |
| Retention | 7 days | 15 days |
| Storage | PersistentVolume (EBS, 10Gi) | PersistentVolume (EBS, 50Gi) |

#### Scrape Targets

| Job Name | Target | Metrics Path | Port |
|----------|--------|-------------|------|
| `config-server` | `config-server.petclinic-{env}:8888` | `/actuator/prometheus` | 8888 |
| `discovery-server` | `discovery-server.petclinic-{env}:8761` | `/actuator/prometheus` | 8761 |
| `api-gateway` | `api-gateway.petclinic-{env}:8080` | `/actuator/prometheus` | 8080 |
| `customers-service` | `customers-service.petclinic-{env}:8081` | `/actuator/prometheus` | 8081 |
| `visits-service` | `visits-service.petclinic-{env}:8082` | `/actuator/prometheus` | 8082 |
| `vets-service` | `vets-service.petclinic-{env}:8083` | `/actuator/prometheus` | 8083 |
| `genai-service` | `genai-service.petclinic-{env}:8084` | `/actuator/prometheus` | 8084 |
| `admin-server` | `admin-server.petclinic-{env}:9090` | `/actuator/prometheus` | 9090 |

### Grafana

| Parameter | Value |
|-----------|-------|
| Namespace | `monitoring` |
| Datasources | Prometheus (auto-configured), Loki (auto-configured) |
| Storage | PersistentVolume (EBS, 5Gi) |
| Admin Credentials | K8s Secret |
| Dashboards | Provisioned via ConfigMap |

#### Dashboard Set

| Dashboard | Key Metrics |
|-----------|-------------|
| Service Overview | All 8 services: up/down status, RPS, error rate |
| Per-Service (x8) | Request rate, error rate, p95/p99 latency |
| JVM Metrics | Heap usage, GC pauses, thread count |

### Alert Rules (Prometheus)

| Alert | Condition | Duration | Severity |
|-------|-----------|----------|----------|
| ServiceDown | `up == 0` for any target | 1m | `critical` |
| HighErrorRate | `rate(http_server_requests_seconds_count{status=~"5.."}[5m]) / rate(http_server_requests_seconds_count[5m]) > 0.05` | 5m | `warning` |
| HighLatency | `histogram_quantile(0.95, rate(http_server_requests_seconds_bucket[5m])) > 0.5` | 5m | `warning` |
| PodRestartLoop | `increase(kube_pod_container_status_restarts_total[15m]) > 3` | 0m | `critical` |
| HighMemoryUsage | `container_memory_working_set_bytes / container_spec_memory_limit_bytes > 0.8` | 5m | `warning` |

### Alertmanager

| Parameter | Value |
|-----------|-------|
| Namespace | `monitoring` |
| Notification Channel | Email (minimum), Slack (recommended) |
| Critical Routing | Immediate notification |
| Warning Routing | Batched (5m group interval) |

### FluentBit (Logging)

| Parameter | Dev | Prod |
|-----------|-----|------|
| Deployment | DaemonSet on all nodes | DaemonSet on all nodes |
| Output | Loki (`http://loki.monitoring:3100`) | Loki (`http://loki.monitoring:3100`) |
| Log Labels | `namespace`, `pod`, `container` | `namespace`, `pod`, `container` |
| Auth | None — Loki is in-cluster, no IAM role required |

### Loki (Log Aggregation)

| Parameter | Dev | Prod |
|-----------|-----|------|
| Namespace | `monitoring` | `monitoring` |
| Port | 3100 | 3100 |
| Image | `grafana/loki` | `grafana/loki` |
| Storage | PersistentVolume (EBS, 10Gi) | PersistentVolume (EBS, 50Gi) |
| Log Retention | 7 days | 30 days |

Loki receives logs from FluentBit and exposes them as a Grafana datasource. Log-based alert rules are defined as Loki alerting rules and routed through Alertmanager — same alert pipeline as Prometheus.

#### Loki Alert Rules

| Alert | LogQL Condition | Duration | Severity |
|-------|----------------|----------|----------|
| `LogErrorSpike` | `rate({namespace=~"petclinic-.*"} \|= "ERROR" [5m]) > 0.5` | 5m | `warning` |
| `JVMOutOfMemory` | `count_over_time({namespace=~"petclinic-.*"} \|= "OutOfMemoryError" [5m]) > 0` | 0m | `critical` |

### Zipkin (Tracing)

| Parameter | Value |
|-----------|-------|
| Namespace | `tracing` |
| Port | 9411 |
| Image | `openzipkin/zipkin` |
| Services send traces via | OpenTelemetry exporter (configured in Spring Cloud Config) |

---

## IRSA Roles

Five IAM Roles for Service Accounts, each with OIDC trust policy scoped to a specific Kubernetes ServiceAccount. FluentBit no longer requires an IRSA role — it sends logs to Loki in-cluster.

Ownership: the `eks` module creates the OIDC provider and the EBS CSI role (PETPLAT-84) and exports `oidc_provider_arn` and `oidc_provider_url`. The ESO, AWS Load Balancer Controller, ArgoCD and Karpenter roles are created by their own stories using those outputs.

| Role Name Pattern | K8s ServiceAccount | Namespace | IAM Policy | Used By |
|-------------------|--------------------|-----------|------------|---------|
| `petclinic-{env}-eso-role` | `external-secrets-sa` | `external-secrets` | `secretsmanager:GetSecretValue`, `secretsmanager:DescribeSecret` on `arn:aws:secretsmanager:eu-central-1:{account}:secret:petclinic/*` | ESO |
| `petclinic-{env}-lb-controller-role` | `aws-load-balancer-controller` | `kube-system` | AWS Load Balancer Controller IAM policy (managed) | ALB Controller |
| `petclinic-{env}-ebs-csi-role` | `ebs-csi-controller-sa` | `kube-system` | `AmazonEBSCSIDriverPolicy` (AWS managed) | EBS CSI Driver |
| `petclinic-{env}-argocd-role` | `argocd-server` | `argocd` | Minimal: only needed if ArgoCD accesses AWS resources directly (optional) | ArgoCD |
| `petclinic-{env}-karpenter-role` | `karpenter` | `kube-system` | Four tag-scoped customer managed policies; no `ec2:*` or `sqs:*` (PETPLAT-73, [ADR-0018](adr/0018-karpenter-installation-and-iam.md)) | Karpenter |

### IRSA Trust Policy Template

```json
{
  "Version": "2012-10-17",
  "Statement": [{
    "Effect": "Allow",
    "Principal": {
      "Federated": "arn:aws:iam::{account}:oidc-provider/{oidc-provider}"
    },
    "Action": "sts:AssumeRoleWithWebIdentity",
    "Condition": {
      "StringEquals": {
        "{oidc-provider}:sub": "system:serviceaccount:{namespace}:{sa-name}",
        "{oidc-provider}:aud": "sts.amazonaws.com"
      }
    }
  }]
}
```

---

## Security Controls

### Encryption Matrix

| Resource | Encryption at Rest | Encryption in Transit | Key |
|----------|-------------------|----------------------|-----|
| RDS MySQL | KMS (AWS default key) | SSL available (not enforced by default) | AWS managed |
| S3 (state bucket) | SSE-S3 (AES256) | HTTPS enforced | AWS managed |
| EBS Volumes | Default encryption enabled | N/A | AWS managed |
| ECR Images | AES256 | HTTPS | AWS managed |
| Secrets Manager | KMS (AWS default `aws/secretsmanager` key) | HTTPS | AWS managed |
| ALB | N/A | TLS termination (ACM cert) | ACM |

### Kubernetes Network Policies

| Policy | Namespace | Effect |
|--------|-----------|--------|
| Default deny ingress | `petclinic-{env}` | Deny all ingress by default |
| Config Server allow | `petclinic-{env}` | Allow ingress to 8888 from all pods in namespace |
| Discovery Server allow | `petclinic-{env}` | Allow ingress to 8761 from all pods in namespace |
| API Gateway allow | `petclinic-{env}` | Allow ingress to 8080 from ALB (ingress controller) |
| Domain services allow | `petclinic-{env}` | Allow ingress to 8081-8084 from API Gateway pods only |
| Admin Server allow | `petclinic-{env}` | Allow ingress to 9090 from internal only |
| Egress allow | `petclinic-{env}` | Allow egress to Config Server, Discovery, RDS, DNS (53), HTTPS (443) |

### Pod Security Admission

| Namespace | Enforce | Warn | Audit |
|-----------|---------|------|-------|
| `petclinic-dev` | `baseline` | `restricted` | `restricted` |
| `petclinic-prod` | `baseline` | `restricted` | `restricted` |

---

## Scaling and Cost

### Monthly Cost Estimate

The cost breakdown, scenarios, price sources and optimization recommendations are in [Cost Breakdown](cost.md) (PETPLAT-76). Summary for dev, eu-central-1, list prices before credits, checked 2026-12-18:

| Scenario | Per month |
|----------|-----------|
| Dev running 24/7 | about $242 |
| Dev running 40 h/week, stopped with `scripts/stop-env.sh` the rest of the time | about $136 |
| Dev stopped all month with `scripts/stop-env.sh` | about $106 |
| Prod as designed (not deployed): 2 x `t4g.small` | about $181 (about $243 with dev-size nodes) |

- **Main costs (dev, 24/7):** EKS control plane $73, 3 x `t4g.medium` On-Demand nodes $84, ALB and its public IPv4 addresses $27, control-plane logs about $21.
- **Still billing when stopped:** the EKS control plane, the ALB and its two public IPv4 addresses, persistent volumes and RDS storage (about $105 a month). The stop script does not remove them.
- **No NAT Gateway**, by design (nodes are in public subnets; security groups are the perimeter).
- **Not free tier:** `t4g.medium` nodes and the ALB have no free tier in this account. The earlier table (about $80 a month, two `t4g.small` nodes at $0) no longer applies. Tearing the environment down with Terraform between sessions is the cheapest option; see [Cost Breakdown](cost.md#cost-optimization-recommendations).
- **Credits:** AWS credits covered all December usage so far, so the net charge was $0.00. The estimate above is gross usage. See [AWS Budget alerts](#budget-alerts) for the $5 budget, which measures gross usage.

### Spot Instance Configuration (Dev — Optional)

| Parameter | Value |
|-----------|-------|
| Instance Types (mixed) | `t4g.small`, `t4g.medium` |
| Capacity Type | `SPOT` (with on-demand fallback) |
| Savings | ~60-70% on compute (when free trial expires) |

> **Note:** While the Graviton free trial is active, spot instances provide no cost benefit. This configuration is documented for when the free trial expires or for production use with larger instances.

### Budget Alerts

#### Existing budget (PETPLAT-75)

One account-wide AWS Budget, not one per environment. It was created outside Terraform and is not managed by it. Checked on 2026-12-17.

| Setting | Value |
|---------|-------|
| Name | `petclinic-new-account-monthly-budget` |
| Type | `COST`, `MONTHLY` |
| Limit | $5.00 USD |
| Time period | 2026-11-01 to 2087-06-15 (UTC) |
| Metric | `UnblendedCost` |
| Filter | `FilterExpression`: not `RECORD_TYPE` in (`Credit`, `Refund`), so credits and refunds are excluded |

| Notification (greater than, % of limit) | Status on 2026-12-17 | Email subscribers |
|------------------------------------------|----------------------|-------------------|
| Actual 50% | Created and verified | 1 |
| Actual 80% | Created and verified | 1 |
| Actual 85% | Existing, verified | 1 |
| Actual 100% | Existing, verified | 1 |
| Forecasted 100% | Existing, verified | 1 |

The 50% and 80% notifications were created on 2026-12-17 with `create-notification`. The budget was checked before and after: the $5 monthly limit and the credit and refund exclusions are unchanged, as is the rest of its definition, and the three earlier notifications were not modified.

Recipient addresses are held only in AWS Budgets, never in this repository. **Email delivery has not been independently confirmed.** See [runbook, AWS Budget alerts](runbook.md#aws-budget-alerts-petplat-75).

**Why not Terraform:** the budget uses `FilterExpression` and `Metrics`, which the `aws_budgets_budget` resource in AWS provider 5.100.0 does not have. The provider and the Terraform roots are not being changed, and the budget is not imported. Alerts are managed with notification-specific AWS CLI operations instead.

| PETPLAT-75 acceptance criterion | Status |
|---------------------------------|--------|
| Terraform resource for AWS Budget | **Not met** |
| Monthly budget threshold configurable | **Not met** (limit stays $5) |
| Alert at 50%, 80%, 100% of budget | **Met** (created through the AWS CLI, not Terraform) |
| Email notification to configurable address | **Met through the AWS CLI** (chosen when a notification is created); delivery not independently confirmed |
| `terraform validate` passes | Not applicable, no Terraform change |

#### Original design (not implemented)

| Environment | Monthly Budget | Alert at |
|-------------|---------------|----------|
| Dev | $100 | 50%, 80%, 100% |
| Prod | $100 | 50%, 80%, 100% |
| Notification | Email to configurable address | — |

---

## Docker Build

### Build Command

Images are built in two steps: Maven builds the JARs, then Docker Buildx builds and pushes the `linux/arm64` image for each service. The Maven `buildDocker` profile is **not** used for ECR images: it builds locally with the `springcommunity/` prefix and cannot push to ECR.

```bash
# Manual build and push (PETPLAT-85), run from the platform repo; see docs/runbook.md for the full procedure
(cd ../spring-petclinic-microservices && ./mvnw clean install)
scripts/ecr-login.sh
scripts/build-push.sh --app-dir ../spring-petclinic-microservices --tag "$(git -C ../spring-petclinic-microservices rev-parse --short=7 HEAD)" --env dev
```

`scripts/build-push.sh` runs `docker buildx build --platform linux/arm64 --push` per service, using the application repo's `docker/Dockerfile` with each module's `target/` directory as the build context.

| Workflow | Used for | Image build |
|----------|----------|-------------|
| Manual (`scripts/build-push.sh`) | First-time and ad hoc pushes (PETPLAT-85) | `docker buildx` per service, tag = application commit short SHA |
| CI (`build-push.yml`, see [CI/CD Pipeline](#cicd-pipeline)) | Subsequent builds, as designed (see [CI/CD Pipeline](#cicd-pipeline) for the workflow status) | `docker buildx` with QEMU on x86 runners, tag = `${GITHUB_SHA::7}` |

> **Important:** EKS nodes are ARM64 (Graviton). All Docker images MUST be built for `linux/arm64`. The base image `eclipse-temurin:17` supports multi-arch. Local builds on Apple Silicon (M1/M2/M3) produce ARM images natively. CI/CD builds on x86 GitHub Actions runners require `docker buildx` with QEMU emulation (see [CI/CD Pipeline](#cicd-pipeline)).

### Dockerfile Details

| Parameter | Value |
|-----------|-------|
| Dockerfile Location | `docker/Dockerfile` (shared by all services) |
| Base Image | `eclipse-temurin:17` |
| Build Strategy | Multi-stage (builder + runtime) |
| Layer Extraction | `java -Djarmode=layertools -jar application.jar extract` |
| Layers | `dependencies/`, `spring-boot-loader/`, `snapshot-dependencies/`, `application/` |
| Entrypoint | `java org.springframework.boot.loader.launch.JarLauncher` |
| Build Args | `ARTIFACT_NAME` (JAR name), `EXPOSED_PORT` (service port) |
| Default Profile | `SPRING_PROFILES_ACTIVE=docker` (ENV in Dockerfile) |
| Target Platform | `linux/arm64` (for Graviton t4g nodes) |
| Memory Limit | 512M (set in Docker Compose, enforce in K8s) |
| Local Image Prefix | `springcommunity/` (from Maven pom.xml, e.g., `springcommunity/spring-petclinic-api-gateway`) |

> **Note:** The Maven build produces images with the `springcommunity/` prefix (e.g., `springcommunity/spring-petclinic-customers-service`). The CI/CD pipeline re-tags and pushes to ECR using the `petclinic-{env}/{service}` naming convention.

> **Warning:** The `docker.image.exposed.port` property in each service's pom.xml is a build-time metadata value for the Dockerfile `EXPOSE` directive. Several services have **incorrect values** (copy-paste from template): API Gateway, Visits, Vets, and GenAI all show `8081` in their pom.xml. The actual runtime ports come from the Config Server's Git repository, not from this property. Do NOT rely on pom.xml exposed ports — use the Service Inventory table above.

### Artifact-to-Image Mapping

| Maven Module | JAR Artifact | ECR Repository |
|--------------|-------------|----------------|
| `spring-petclinic-config-server` | `spring-petclinic-config-server-*.jar` | `petclinic-{env}/config-server` |
| `spring-petclinic-discovery-server` | `spring-petclinic-discovery-server-*.jar` | `petclinic-{env}/discovery-server` |
| `spring-petclinic-api-gateway` | `spring-petclinic-api-gateway-*.jar` | `petclinic-{env}/api-gateway` |
| `spring-petclinic-customers-service` | `spring-petclinic-customers-service-*.jar` | `petclinic-{env}/customers-service` |
| `spring-petclinic-visits-service` | `spring-petclinic-visits-service-*.jar` | `petclinic-{env}/visits-service` |
| `spring-petclinic-vets-service` | `spring-petclinic-vets-service-*.jar` | `petclinic-{env}/vets-service` |
| `spring-petclinic-genai-service` | `spring-petclinic-genai-service-*.jar` | `petclinic-{env}/genai-service` |
| `spring-petclinic-admin-server` | `spring-petclinic-admin-server-*.jar` | `petclinic-{env}/admin-server` |

---

## Terraform Modules

### Module: `vpc`

**Path:** `terraform/modules/vpc/`

| Input Variable | Type | Description | Default |
|---------------|------|-------------|---------|
| `project` | string | Project name | `"petclinic"` |
| `environment` | string | Environment (dev/prod) | — |
| `vpc_cidr` | string | VPC CIDR block | — |
| `public_subnet_cidrs` | list(string) | Public subnet CIDRs | — |
| `availability_zones` | list(string) | AZs for subnets | — |
| `tags` | map(string) | Additional tags | `{}` |

| Output | Type | Description |
|--------|------|-------------|
| `vpc_id` | string | VPC ID |
| `subnet_ids` | list(string) | Public subnet IDs (alias of `public_subnet_ids`, required by the PETPLAT-6 acceptance criteria) |
| `public_subnet_ids` | list(string) | Public subnet IDs |
| `internet_gateway_id` | string | Internet gateway ID |
| `public_route_table_id` | string | Public route table ID |
| `eks_cluster_sg_id` | string | EKS cluster security group ID |
| `eks_node_sg_id` | string | EKS node security group ID |
| `rds_sg_id` | string | RDS security group ID |
| `alb_sg_id` | string | ALB security group ID |

### Module: `eks`

**Path:** `terraform/modules/eks/`

**Provider:** `hashicorp/aws >= 5.100.0, < 6.0` (the locked version is 5.100.0; no 6.x upgrade). The cluster name is `{project}-{environment}` and must equal the name the `vpc` module uses in the `kubernetes.io/cluster/{name}` subnet tag.

| Input Variable | Type | Description | Default |
|---------------|------|-------------|---------|
| `project` | string | Project name | `"petclinic"` |
| `environment` | string | Environment (`dev` or `prod`, validated) | — |
| `cluster_version` | string | Kubernetes version | `"1.36"` |
| `subnet_ids` | list(string) | Subnet IDs for cluster | — |
| `cluster_sg_id` | string | Cluster security group ID (added as an additional cluster SG) | — |
| `node_sg_id` | string | Node security group ID (attached through the launch template) | — |
| `public_access_cidrs` | list(string) | CIDRs allowed to reach the public API endpoint; empty list and `0.0.0.0/0` rejected | — (required) |
| `log_retention_days` | number | Retention of the control-plane log group | `7` (prod sets `30`) |
| `access_entries` | map(object) | Explicit EKS access entries: `principal_arn` and optional `policy_arn` (default `AmazonEKSClusterAdminPolicy`); at least one administrator entry required | — (required) |
| `addon_versions` | object | Pinned versions: `vpc_cni`, `kube_proxy`, `coredns`, `metrics_server` (optional) and `aws_ebs_csi_driver` (required). The `kube_proxy` version must start with `v<cluster_version>.` | `vpc_cni`, `kube_proxy`, `coredns`, `metrics_server`: pinned for 1.36; `aws_ebs_csi_driver`: none |
| `node_instance_types` | list(string) | Instance types for nodes | `["t4g.small"]` |
| `node_ami_type` | string | AMI type for nodes; only `AL2023_ARM_64_STANDARD` is accepted | `"AL2023_ARM_64_STANDARD"` |
| `node_min_size` | number | Min node count | `2` |
| `node_max_size` | number | Max node count | `4` |
| `node_desired_size` | number | Desired node count | `2` |
| `node_disk_size` | number | Root volume size in GB (launch template) | `20` |
| `node_imds_hop_limit` | number | IMDS hop limit on nodes | `1` |
| `tags` | map(string) | Additional tags | `{}` |

| Output | Type | Description |
|--------|------|-------------|
| `cluster_name` | string | EKS cluster name |
| `cluster_arn` | string | EKS cluster ARN |
| `cluster_endpoint` | string | EKS API endpoint |
| `cluster_ca_certificate` | string | Cluster CA certificate (base64) |
| `cluster_security_group_id` | string | EKS-managed cluster security group ID |
| `oidc_provider_arn` | string | OIDC provider ARN |
| `oidc_provider_url` | string | OIDC provider URL |
| `node_group_name` | string | Managed node group name |
| `node_role_arn` | string | Node IAM role ARN |
| `node_role_name` | string | Node IAM role name |
| `ebs_csi_role_arn` | string | EBS CSI driver IRSA role ARN |
| `kubeconfig_command` | string | `aws eks update-kubeconfig` command for the cluster |

### Module: `ecr`

**Path:** `terraform/modules/ecr/`

Uses `aws_ecr_repository` with lifecycle policies, scan-on-push, and configurable tag immutability.

| Input Variable | Type | Description | Default |
|---------------|------|-------------|---------|
| `project` | string | Project name, used in repository names (`{project}-{environment}/{service}`) | `"petclinic"` |
| `environment` | string | Environment name, `dev` or `prod` (validated) | — |
| `service_names` | list(string) | Service names; one repository per name (non-empty, no duplicates, valid ECR path segments) | — |
| `image_tag_mutability` | string | `MUTABLE` or `IMMUTABLE` (validated) | `"MUTABLE"` |
| `max_image_count` | number | Newest tagged images kept per repository (>= 1) | `10` |
| `untagged_expiry_days` | number | Days after push when untagged images expire (>= 1) | `7` |
| `tags` | map(string) | Additional tags; `Project`, `Environment` and `ManagedBy` are always set | `{}` |

| Output | Type | Description |
|--------|------|-------------|
| `repository_urls` | map(string) | Map of service_name → ECR repository URL |
| `repository_arns` | map(string) | Map of service_name → ECR repository ARN |

> **Note:** ECR repos are created per environment (`petclinic-dev/`, `petclinic-prod/`). Tag mutability is MUTABLE for dev, IMMUTABLE for prod.

### Module: `rds`

**Path:** `terraform/modules/rds/`

| Input Variable | Type | Description | Default |
|---------------|------|-------------|---------|
| `project` | string | Project name | `"petclinic"` |
| `environment` | string | Environment | — |
| `subnet_ids` | list(string) | Subnet IDs for DB subnet group | — |
| `security_group_id` | string | RDS security group ID | — |
| `instance_class` | string | RDS instance class | `"db.t4g.micro"` |
| `allocated_storage` | number | Initial storage in GB | `20` |
| `max_allocated_storage` | number | Max autoscale storage in GB | `20` |
| `multi_az` | bool | Multi-AZ deployment | `false` |
| `backup_retention_period` | number | Backup retention in days | `7` |
| `skip_final_snapshot` | bool | Skip final snapshot on delete | `true` |
| `deletion_protection` | bool | Deletion protection | `false` |
| `tags` | map(string) | Additional tags | `{}` |

| Output | Type | Description |
|--------|------|-------------|
| `endpoint` | string | RDS endpoint hostname |
| `port` | number | RDS port (3306) |
| `db_instance_id` | string | RDS instance ID |
| `secret_arn` | string | Secrets Manager secret ARN for RDS credentials |

### Module: `dns`

**Path:** `terraform/modules/dns/`

| Input Variable | Type | Description | Default |
|---------------|------|-------------|---------|
| `domain_name` | string | Domain name for hosted zone | — |
| `tags` | map(string) | Additional tags | `{}` |

| Output | Type | Description |
|--------|------|-------------|
| `zone_id` | string | Route 53 hosted zone ID |
| `name_servers` | list(string) | NS records for delegation |
| `certificate_arn` | string | ACM certificate ARN |

### Module: `secrets`

**Path:** `terraform/modules/secrets/`

Uses `aws_secretsmanager_secret` and `aws_secretsmanager_secret_version` resources.

| Input Variable | Type | Description | Default |
|---------------|------|-------------|---------|
| `project` | string | Project name | `"petclinic"` |
| `environment` | string | Environment | — |
| `openai_api_key` | string | OpenAI API key value | — (sensitive) |
| `tags` | map(string) | Additional tags | `{}` |

| Output | Type | Description |
|--------|------|-------------|
| `openai_secret_arn` | string | Secrets Manager ARN for OpenAI API key |

Note: RDS credentials are NOT managed by this module — they are in the `rds` module (PETPLAT-23).

### Module: `karpenter`

**Path:** `terraform/modules/karpenter/`

Provisions the IAM roles, SQS queue, and EventBridge rules needed for Karpenter.

| Input Variable | Type | Description | Default |
|---------------|------|-------------|---------|
| `project` | string | Project name | `"petclinic"` |
| `environment` | string | Environment | — |
| `cluster_name` | string | EKS cluster name | — |
| `oidc_provider_arn` | string | OIDC provider ARN (for IRSA) | — |
| `node_role_arn` | string | Node IAM role ARN (for Karpenter-managed nodes) | — |
| `node_role_name` | string | Node IAM role name, for the instance profile | — |
| `oidc_provider_url` | string | OIDC issuer without `https://` | — |
| `region` | string | AWS region | `"eu-central-1"` |
| `tags` | map(string) | Additional tags | `{}` |

| Output | Type | Description |
|--------|------|-------------|
| `karpenter_role_arn` | string | Karpenter controller IRSA role ARN |
| `karpenter_queue_name` | string | SQS interruption queue name |
| `karpenter_instance_profile_name` | string | Instance profile for Karpenter-launched nodes |
| `karpenter_version` | string | Chart version the policies were written for (`1.14.5`) |
| `namespace`, `service_account_name` | string | Service account the role trusts |

Wired into dev only (PETPLAT-73). The Helm charts, `NodePool` and `EC2NodeClass` are installed outside Terraform: see [ADR-0018](adr/0018-karpenter-installation-and-iam.md), which also lists where the implementation differs from the examples above.

## Helm Charts

### Architecture Decision

Helm replaces plain K8s YAML + Kustomize overlays. A **single generic chart** (`helm/petclinic-service/`) is shared by all 8 services. Per-service and per-environment configuration is in `helm-values/`. See [ADR-0007](#adr-index).

### Chart Structure

```
helm/
└── petclinic-service/
    ├── Chart.yaml              # name: petclinic-service, version: 0.1.0
    ├── values.yaml             # Defaults (common to all services)
    └── templates/
        ├── deployment.yaml     # Deployment with probes, resources, env vars, init containers
        ├── service.yaml        # ClusterIP Service
        ├── configmap.yaml      # Non-secret configuration
        ├── serviceaccount.yaml # ServiceAccount with IRSA annotation
        ├── hpa.yaml            # HPA (conditional on .Values.autoscaling.enabled)
        ├── pdb.yaml            # PDB (conditional on .Values.podDisruptionBudget.enabled)
        └── _helpers.tpl        # Template helpers (labels, names, selectors)
```

### values.yaml Defaults

```yaml
replicaCount: 1
image:
  repository: ""   # Set per-service: {account}.dkr.ecr.eu-central-1.amazonaws.com/petclinic-{env}/{service}
  tag: "latest"    # Overridden by CI/CD
  pullPolicy: IfNotPresent

service:
  port: 8080       # Overridden per-service

resources:
  requests:
    cpu: 100m
    memory: 128Mi
  limits:
    cpu: 500m
    memory: 512Mi

probes:
  readiness:
    path: /actuator/health/readiness
    initialDelaySeconds: 30
    periodSeconds: 10
  liveness:
    path: /actuator/health/liveness
    initialDelaySeconds: 60
    periodSeconds: 15

env: []              # Additional env vars (set per-service)
initContainers: []   # Wait-for containers (set per-service)

autoscaling:
  enabled: false
  minReplicas: 1
  maxReplicas: 4
  targetCPUUtilizationPercentage: 70

podDisruptionBudget:
  enabled: false
  minAvailable: 1

securityContext:
  runAsNonRoot: true
  runAsUser: 1000
  fsGroup: 1000
```

### Per-Service Values (`helm-values/`)

```
helm-values/
├── config-server.yaml         # port: 8888, no init containers, no MySQL
├── discovery-server.yaml      # port: 8761, wait-for-config init container
├── api-gateway.yaml           # port: 8080, higher CPU (200m/1000m)
├── customers-service.yaml     # port: 8081, MySQL env vars, wait-for inits
├── visits-service.yaml        # port: 8082, MySQL env vars, wait-for inits
├── vets-service.yaml          # port: 8083, MySQL env vars, wait-for inits
├── genai-service.yaml         # port: 8084, OPENAI_API_KEY env var
├── admin-server.yaml          # port: 9090
├── dev.yaml                   # Dev overrides: replicas=1, no HPA, no PDB
└── prod.yaml                  # Prod overrides: replicas=2, HPA enabled, PDB enabled
```

### Helm Install / Upgrade Command

```bash
# Deploy a service (example: customers-service to dev)
helm upgrade --install customers-service helm/petclinic-service/ \
  -n petclinic-dev \
  -f helm-values/customers-service.yaml \
  -f helm-values/dev.yaml \
  --set image.tag=${SHA}
```

This manual command is untested (see [helm-guide.md](helm-guide.md#3-deploy-a-service-manually-documented-untested)). Dev is deployed by Argo CD, not by running it: see [GitOps with ArgoCD](#gitops-with-argocd).

---

## GitOps with ArgoCD

### Architecture Decision

ArgoCD handles all deployments (CD). GitHub Actions is CI-only (build, push, commit image tags). ArgoCD watches the Git repo and syncs automatically (dev) or after manual approval (prod). See [ADR-0008](#adr-index).

### ArgoCD Installation

| Parameter | Value |
|-----------|-------|
| Namespace | `argocd` |
| Installation | `kubectl apply -n argocd -f k8s/argocd/install/` |
| Version | v3.6.4 (pinned in the install manifests; installed on the Dev cluster, see [argocd.md](argocd.md)) |
| Access | `kubectl port-forward svc/argocd-server -n argocd 8443:443` |
| Admin password | Auto-generated, stored in `argocd-initial-admin-secret` |

### Application CRDs

Each service gets an ArgoCD `Application` CRD per environment:

```
k8s/argocd/applications/
├── dev/
│   ├── config-server.yaml
│   ├── discovery-server.yaml
│   ├── api-gateway.yaml
│   ├── customers-service.yaml
│   ├── visits-service.yaml
│   ├── vets-service.yaml
│   ├── genai-service.yaml
│   └── admin-server.yaml
└── prod/
    └── (same 8 files, different sync policy)
```

### Application CRD Template

```yaml
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: "{service}-{env}"
  namespace: argocd
spec:
  project: default
  source:
    repoURL: https://github.com/{your-username}/petclinic-platform.git
    targetRevision: main
    path: helm/petclinic-service
    helm:
      valueFiles:
        - ../../helm-values/{service}.yaml
        - ../../helm-values/{env}.yaml
  destination:
    server: https://kubernetes.default.svc
    namespace: "petclinic-{env}"
  syncPolicy:
    automated:           # Dev: auto-sync
      prune: true
      selfHeal: true
    # Prod: remove automated block, require manual sync
```

### Sync Policies

| Environment | Auto-Sync | Prune | Self-Heal | Manual Approval | Current status |
|-------------|-----------|-------|-----------|-----------------|----------------|
| Dev | Yes | Yes | Yes | No | **Deployed and managed by Argo CD.** Seven of eight applications Synced and Healthy. `genai-service-dev` is OutOfSync / Missing (`openai-api-key` secret not configured) |
| Prod | No | No | No | Yes (via ArgoCD UI/CLI) | **Manifests prepared (PETPLAT-114), not applied, not deployed.** PETPLAT-116 did not test Prod |

### GitOps Flow

```
Developer pushes code → GitHub Actions builds + pushes ARM64 images to ECR
  → GitHub Actions commits image tag to helm-values/{service}.yaml
    → ArgoCD detects Git change
      → Dev: auto-syncs immediately
      → Prod: queues sync, requires manual approval in ArgoCD UI
```

### Epic 17 status

| Ticket | Scope | Status |
|--------|-------|--------|
| PETPLAT-112 | Argo CD installation and setup | Completed |
| PETPLAT-113 | Dev GitOps configuration (Dev Applications, auto-sync with prune and self-heal) | Completed |
| PETPLAT-114 | Production GitOps configuration (manual-sync Applications) | Completed as prepared manifests only: not applied, nothing deployed to Prod |
| PETPLAT-115 | Argo CD RBAC | Completed |
| PETPLAT-116 | End-to-end Dev GitOps test | Completed (below). Dev only |

### Verification (PETPLAT-116)

PETPLAT-116 tested a **manually committed** image-tag change for `admin-server` in Dev: the Argo CD auto-sync deployment, health verification and rollback all completed successfully. It was not a Production deployment or rollback, `genai-service` was excluded, and it did **not** validate the CI image-update workflow. Details: [dev-deployment-readiness.md](dev-deployment-readiness.md#end-to-end-gitops-test-petplat-116).

| Step | Commit | Result |
|------|--------|--------|
| Deploy `e8b747a` to `ad6ed36` | `70aa1b3` | Helm render and lint passed. Argo CD auto-synced; the Deployment ran `ad6ed36` and the pod was `1/1 Running` |
| Rollback to `e8b747a` | `4c747cf` | Argo CD synced the rollback (Synced and Healthy); the Deployment returned to `e8b747a` and the replacement pod was `1/1 Running` |
| Cleanup of temporary override | `4f8bd4c` | Temporary `helm-values/admin-server-dev.yaml` removed. Application restored to `helm-values/admin-server.yaml` and `helm-values/dev.yaml`, and the user manually applied the restored manifest to the live cluster. Pushed. Final image `e8b747a` |

- **Manual apply of the Application:** the live Application required a manual `kubectl apply` after its Git manifest changed.
- **Manual commits, not CI:** the image tag was changed by manual commits, so this test does not validate the CI image-tag update workflow.
- **Functional checks completed:** Config Server communication in logs, Eureka HTTP 200 with Admin Server UP, port 9090, and the PetClinic homepage (Owners, Vets, Visits) verified in a browser.
- **Final status:** seven Dev applications (`admin-server`, `api-gateway`, `config-server`, `customers-service`, `discovery-server`, `vets-service`, `visits-service`, each `-dev`) Synced and Healthy.
- **Known exception:** `genai-service-dev` is OutOfSync / Missing because the `openai-api-key` Kubernetes secret is not configured. That secret was not created as part of this test, and GenAI was not deployed. Not all eight Dev applications are healthy.
- The Dev-only zero-surge `strategy` (`maxSurge: 0`, `maxUnavailable: 1`) in `helm-values/dev.yaml` remains in place.

---

## Karpenter (Node Autoscaling)

### Architecture Decision

Karpenter replaces Cluster Autoscaler. It provisions nodes directly via EC2 Fleet API (faster scaling, better Spot diversification). See [ADR-0009](#adr-index).

### Prerequisites (Terraform)

| Resource | Purpose |
|----------|---------|
| Karpenter Controller IRSA Role | Permissions to manage EC2 instances |
| SQS Queue | Receives EC2 Spot interruption notices |
| EventBridge Rules | Routes Spot interruption, rebalance, and health events to SQS |
| Instance Profile | Attached to Karpenter-launched nodes |

### Karpenter Installation

| Parameter | Value |
|-----------|-------|
| Namespace | `kube-system` |
| Installation | Helm chart: `oci://public.ecr.aws/karpenter/karpenter` |
| ServiceAccount | `karpenter` (annotated with IRSA role) |

### NodePool (Kubernetes CRD)

```yaml
apiVersion: karpenter.sh/v1
kind: NodePool
metadata:
  name: default
spec:
  template:
    spec:
      requirements:
        - key: kubernetes.io/arch
          operator: In
          values: ["arm64"]
        - key: karpenter.sh/capacity-type
          operator: In
          values: ["on-demand"]       # Use "spot" + "on-demand" when free trial expires
        - key: node.kubernetes.io/instance-type
          operator: In
          values: ["t4g.small", "t4g.medium"]
      nodeClassRef:
        group: karpenter.k8s.aws
        kind: EC2NodeClass
        name: default
  limits:
    cpu: "8"
    memory: "16Gi"
  disruption:
    consolidationPolicy: WhenEmptyOrUnderutilized
    consolidateAfter: 30s
```

### EC2NodeClass (Kubernetes CRD)

```yaml
apiVersion: karpenter.k8s.aws/v1
kind: EC2NodeClass
metadata:
  name: default
spec:
  amiSelectorTerms:
    - alias: al2023@latest
  subnetSelectorTerms:
    - tags:
        kubernetes.io/cluster/petclinic-{env}: "shared"
  securityGroupSelectorTerms:
    - tags:
        Name: "petclinic-{env}-eks-node-sg"
  instanceProfile: "petclinic-{env}-karpenter-node-profile"
  blockDeviceMappings:
    - deviceName: /dev/xvda
      ebs:
        volumeSize: 20Gi
        volumeType: gp3
```

> **Note:** When the Graviton free trial is active, use `on-demand` only. After expiry, add `spot` to `capacity-type` for cost savings. Karpenter's Spot diversification picks the cheapest available instance type.

---

## ADR Index

Architecture Decision Records are stored in `docs/adr/`.

| ADR | Title | Status | Summary |
|-----|-------|--------|---------|
| ADR-0001 | All-public subnet design (no NAT Gateway) | Accepted | Cost optimization for student learning. SGs are the perimeter. Saves ~$35-65/mo. Trade-off: less defense-in-depth. |
| ADR-0002 | EKS over ECS | Accepted | EKS chosen for industry relevance and Kubernetes learning. ECS would be simpler but less transferable. |
| ADR-0003 | Shared RDS instance for all services | Accepted | Single `petclinic` database shared by 3 services. Matches app design (FK constraints cross-service). Simpler ops, lower cost. |
| ADR-0004 | Plain K8s YAML over Helm | Superseded by ADR-0007 | Originally chose Kustomize for transparency. Superseded by Helm for industry relevance. |
| ADR-0005 | GitHub Actions with OIDC federation | Accepted | No long-lived AWS credentials. OIDC federation is the AWS-recommended pattern. GitHub Actions for CI. |
| ADR-0006 | Single-AZ RDS for both environments | Accepted | Cost optimization for learning. Multi-AZ doubles RDS cost. Students learn when to enable it. |
| ADR-0007 | Helm over plain K8s YAML | Accepted | Generic Helm chart shared across 8 services. Per-service values files. Industry-standard packaging. Enables ArgoCD GitOps. Trade-off: Helm templating is less transparent than raw YAML. |
| ADR-0008 | ArgoCD for GitOps (CD) | Accepted | ArgoCD watches Git, syncs Helm releases. CI (GitHub Actions) pushes images and commits tags. CD is fully declarative. Dev auto-syncs, prod requires manual approval. |
| ADR-0009 | Karpenter over Cluster Autoscaler | Accepted | Faster node provisioning, better Spot diversification, EC2 Fleet API. Industry trend replacing CAS. Trade-off: more complex IAM setup. |
| ADR-0010 | ECR Private (production-correct pattern) | Accepted | Private ECR teaches the production pattern: IAM-controlled access, lifecycle policies, scan-on-push, tag immutability. Cost: ~$1/month — negligible. |
| ADR-0011 | Secrets Manager for secrets storage | Accepted | Industry-standard secrets management ($0.40/secret/month, ~$1.20 total). Built-in rotation capability, fine-grained IAM. Teaches students the production-grade approach. |
| ADR-0012 | ALB `ip` target type and Terraform-owned ALB security groups | Accepted | ALB targets pod IPs on 8080; no NodePort rules. Terraform owns the ALB SG and ALB-to-node rules; the Ingress sets `security-groups` and `manage-backend-security-group-rules: "false"`. Node group must use the Terraform node SG. |
| ADR-0013 | EKS Kubernetes 1.36 with AL2023 ARM64 nodes | Accepted | Replaces the 1.29 and `AL2_ARM_64` values (both past AWS support). Upgrade policy `STANDARD`: the control plane auto-upgrades at end of standard support; nodes do not. Add-on versions are pinned per Kubernetes version. Details: `docs/adr/0013-eks-1-36-al2023-arm64-nodes.md`. |
| ADR-0014 | EKS endpoint, access and encryption posture | Accepted | Public and private API endpoint with restricted public CIDRs; explicit access entries with creator admin disabled; AWS-owned key for secrets envelope encryption (no customer KMS key); IMDSv2 with configurable hop limit (default 1); control-plane log group with 7-day (dev) and 30-day (prod) retention. Details: `docs/adr/0014-eks-endpoint-access-and-encryption-posture.md`. |
| ADR-0018 | Karpenter version, IAM and installation boundary | Accepted (dev only) | Karpenter 1.14.5 LTS; AWS resources in Terraform (dev only), charts and CRs outside it; tag-scoped policies; On-Demand only until PETPLAT-74. Details: `docs/adr/0018-karpenter-installation-and-iam.md`. |
