# Petclinic Platform Runbook

**Last Updated:** 2026-12-17
**Purpose:** Day-to-day operating procedures for the Petclinic platform on AWS. This version covers cluster access (PETPLAT-14), EKS add-on upgrades (PETPLAT-84), building and pushing the ARM64 service images to ECR (PETPLAT-21, PETPLAT-85), the database initialization of the shared `petclinic` RDS database (PETPLAT-24), and image rollback procedures (PETPLAT-54, documented but not yet tested); deploy and scaling procedures are added by later stories.

**Related:** [Docker Build (spec)](technical-spec.md#docker-build), [ECR Container Registry (spec)](technical-spec.md#ecr-container-registry), [Cluster Access (spec)](technical-spec.md#cluster-access), [EKS Managed Add-ons (spec)](technical-spec.md#eks-managed-add-ons), [ADR-0014](adr/0014-eks-endpoint-access-and-encryption-posture.md), Terraform module `terraform/modules/eks/`

## Table of Contents

1. [Conventions and prerequisites](#conventions-and-prerequisites)
2. [How cluster access works](#how-cluster-access-works)
3. [Procedures](#procedures)
   - [Procedure: Configure kubectl for a cluster](#procedure-configure-kubectl-for-a-cluster)
   - [Procedure: Add an IAM user or role](#procedure-add-an-iam-user-or-role)
   - [Procedure: Replace an administrator principal](#procedure-replace-an-administrator-principal)
   - [Procedure: Remove access](#procedure-remove-access)
   - [Procedure: Update the operator CIDR](#procedure-update-the-operator-cidr)
   - [Procedure: Recover when no administrator can access the cluster](#procedure-recover-when-no-administrator-can-access-the-cluster)
   - [Procedure: Upgrade EKS add-on versions](#procedure-upgrade-eks-add-on-versions)
   - [Procedure: Build and push service images to ECR](#procedure-build-and-push-service-images-to-ecr-petplat-21-petplat-85)
   - [Rollback procedures (PETPLAT-54)](#rollback-procedures-petplat-54)
   - [Procedure: Roll back an image tag through Git (GitOps)](#procedure-roll-back-an-image-tag-through-git-gitops)
   - [Procedure: Roll back with ArgoCD](#procedure-roll-back-with-argocd)
   - [Procedure: Emergency rollback with kubectl rollout undo](#procedure-emergency-rollback-with-kubectl-rollout-undo)
   - [Rollback test plan (outstanding PETPLAT-54 criterion)](#rollback-test-plan-outstanding-petplat-54-criterion)
4. [Database initialization](#database-initialization-petplat-24)
5. [DNS and Ingress](#dns-and-ingress-e-6)
6. [IAM least privilege](#iam-least-privilege-petplat-68)
7. [AWS Budget alerts](#aws-budget-alerts-petplat-75)
8. [Karpenter node autoscaling](#karpenter-node-autoscaling-petplat-73)
9. [Not covered yet](#not-covered-yet)

## Conventions and prerequisites

- `{env}` is `dev` or `prod`. The cluster is `petclinic-{env}` in `eu-central-1`.
- Placeholders in angle brackets (`<ACCOUNT_ID>`, `<ROLE_NAME>`, `<USER_NAME>`, `<ADMIN_ARN>`, `<PRINCIPAL_ARN>`, `<YOUR_IP>`) must be replaced. Never commit real principal ARNs or IP addresses: they belong in the git-ignored `terraform/environments/{env}/terraform.tfvars`.
- Commands are bash. On Windows run them in Git Bash or WSL, not in PowerShell (for example, the `PLAN_FILE="plan-$(date ...)"` lines are bash syntax). Required tools: AWS CLI v2, `kubectl` (within one minor version of the cluster's Kubernetes version), Terraform 1.6 or later.
- **Status of the Terraform steps:** the `eks` module is wired into the dev and prod environments (PETPLAT-15 and PETPLAT-17), but no cluster has been deployed yet. The `terraform -chdir=terraform/environments/{env} ...` commands below need the required values in `terraform.tfvars` (`access_entries`, `public_access_cidrs` and `addon_versions.aws_ebs_csi_driver`; see `terraform.tfvars.example`). The AWS CLI steps work as soon as the cluster exists. Prod is plan-only until it is explicitly approved.
- Terraform rules (project policy): always save a plan to a unique file, review it, and apply only that exact file. Never apply without a saved plan. Prod changes need explicit approval.
- **Saved plan files are sensitive.** They contain principal ARNs and CIDRs. Do not commit them: stage files by explicit path, never with `git add .` or `git add -A`, and delete old plan files once applied.

## How cluster access works

Access is granted by EKS **access entries**, managed by Terraform from the `access_entries` input of the `eks` module. The cluster is created without the implicit creator administrator, so an entry is the only way in.

| Rule | Detail |
|------|--------|
| Principal | An IAM role or IAM user ARN. A role ARN may include a path (IAM Identity Center roles live under `aws-reserved/sso.amazonaws.com/...`). An assumed-role session ARN (`arn:aws:sts::...`) or the account root is not valid |
| Your identity is a session ARN | `aws sts get-caller-identity` returns `arn:aws:sts::<ACCOUNT_ID>:assumed-role/<ROLE_NAME>/<SESSION>` when you use a role, and that is not the ARN of the access entry. Convert it: `aws iam get-role --role-name <ROLE_NAME> --query Role.Arn --output text` (this also restores any role path) |
| The applying principal has no access | `terraform apply` needs IAM permissions only. The principal that runs it gets no Kubernetes access unless it is also listed in `access_entries` |
| One entry per principal | The same principal cannot appear in two entries (IAM names are case-insensitive). The principal of an entry cannot be changed after creation |
| Replacing an entry is destructive | Changing an entry's `principal_arn`, or renaming its key in `access_entries`, destroys the old entry and creates a new one. If the new principal is wrong or the apply fails, the old access is already gone. Use [Replace an administrator principal](#procedure-replace-an-administrator-principal) |
| Deleted and recreated principals | AWS documents that an entry does not work for an IAM principal that was deleted and recreated, even with the same ARN, because the role or user ID differs ([Create access entries](https://docs.aws.amazon.com/eks/latest/userguide/creating-access-entries.html)). Remove the entry and add it again. IAM Identity Center role names change when a permission set is re-provisioned, which has the same effect |
| At least one administrator | The module refuses `access_entries` without an entry using `AmazonEKSClusterAdminPolicy` |
| Policy (cluster scope) | `AmazonEKSClusterAdminPolicy` (full administrator, the default), `AmazonEKSAdminPolicy`, `AmazonEKSEditPolicy` (read and write), `AmazonEKSViewPolicy` (read only). Policy ARNs are `arn:aws:eks::aws:cluster-access-policy/<name>` |
| IAM permission to connect | `eks:DescribeCluster` on the cluster, needed by `aws eks update-kubeconfig` |
| Network path | The public API endpoint accepts only the CIDRs in `public_access_cidrs`. Inside the VPC the private endpoint is used |

## Procedures

### Procedure: Configure kubectl for a cluster

**When:** first access to a cluster, or the kubeconfig was lost or points at the wrong cluster.
**Who:** any principal that has an access entry, with the IAM permission `eks:DescribeCluster`.
**Time:** 5 minutes.

**Steps:**
1. Check which identity the AWS CLI uses:
   ```bash
   aws sts get-caller-identity
   ```
   For a role this shows a session ARN (`...:assumed-role/<ROLE_NAME>/<SESSION>`). Its role must be the role in an access entry; see the conversion in [How cluster access works](#how-cluster-access-works).
2. Add the cluster to the kubeconfig. The same command is the module output `kubeconfig_command`:
   ```bash
   aws eks update-kubeconfig --name petclinic-{env} --region eu-central-1
   ```
   Or read it from Terraform (after the environment wiring exists):
   ```bash
   terraform -chdir=terraform/environments/{env} output -raw kubeconfig_command
   ```
3. Confirm the active context and list the nodes:
   ```bash
   kubectl config current-context
   kubectl get nodes
   ```

**Verify:**
- `kubectl get nodes` lists the node group nodes. A new node can show `NotReady` for a few minutes while the cluster add-ons start; the command itself still works.
- For an administrator: `kubectl auth can-i '*' '*'` prints `yes`.

**Rollback:**
- Remove the context from your kubeconfig only (no cluster change): `kubectl config delete-context arn:aws:eks:eu-central-1:<ACCOUNT_ID>:cluster/petclinic-{env}`.

**Troubleshooting:**

| Symptom | Likely cause |
|---------|--------------|
| `You must be logged in to the server (Unauthorized)` | The role or user from step 1 has no access entry. Add it (next procedure) |
| `dial tcp ... i/o timeout`, or the request hangs | Your public IP is probably not in `public_access_cidrs`. See [Update the operator CIDR](#procedure-update-the-operator-cidr) |
| `AccessDeniedException` on `DescribeCluster` | Your IAM principal lacks `eks:DescribeCluster` |

### Procedure: Add an IAM user or role

**When:** a new operator or team needs `kubectl` access.
**Who:** infrastructure administrator with Terraform apply rights for the environment.
**Time:** 15 minutes.

**Steps:**
1. Find the ARN of the person's IAM role or user. Use the role or user ARN exactly as IAM shows it, not a session ARN:
   ```bash
   aws iam get-role --role-name <ROLE_NAME> --query Role.Arn --output text
   aws iam get-user --user-name <USER_NAME> --query User.Arn --output text
   ```
2. Add an entry to `access_entries` in the git-ignored `terraform/environments/{env}/terraform.tfvars`. The key is a short lowercase name (letters, digits, hyphens; keep it stable, because renaming it replaces the entry). `policy_arn` defaults to `AmazonEKSClusterAdminPolicy`, so set it for non-administrators:
   ```hcl
   access_entries = {
     admin = {
       principal_arn = "arn:aws:iam::<ACCOUNT_ID>:role/<ADMIN_ROLE_NAME>"
     }
     developers = {
       principal_arn = "arn:aws:iam::<ACCOUNT_ID>:role/<ROLE_NAME>"
       policy_arn    = "arn:aws:eks::aws:cluster-access-policy/AmazonEKSEditPolicy"
     }
   }
   ```
3. Save a plan to a unique file. Expect two resources to add per new principal (the access entry and its policy association) and nothing else:
   ```bash
   PLAN_FILE="plan-$(date -u +%Y%m%dT%H%M%SZ).out"
   terraform -chdir=terraform/environments/{env} plan -input=false -out="$PLAN_FILE"
   ```
4. Review the plan, then apply that exact file. The first line stops the command if `PLAN_FILE` is not set in this shell:
   ```bash
   : "${PLAN_FILE:?run the plan step first in this shell}"
   terraform -chdir=terraform/environments/{env} apply "$PLAN_FILE"
   ```
5. Ask the person to follow [Configure kubectl for a cluster](#procedure-configure-kubectl-for-a-cluster).

**Verify:**
```bash
aws eks list-access-entries --cluster-name petclinic-{env} --region eu-central-1
aws eks list-associated-access-policies --cluster-name petclinic-{env} --principal-arn <PRINCIPAL_ARN> --region eu-central-1
```
- The principal is listed and has the expected policy, and the person's `kubectl get nodes` works.

**Rollback:**
- Remove the entry from `terraform.tfvars` and follow [Remove access](#procedure-remove-access).

### Procedure: Replace an administrator principal

**When:** the administrator ARN was wrong, a team changes its administrator role, or an administrator's IAM principal was recreated.
**Who:** infrastructure administrator with Terraform apply rights, who can still run `kubectl` as an existing administrator.
**Time:** 30 minutes.

Do not edit the `principal_arn` of an existing administrator entry or rename its key: Terraform destroys the old entry and creates the new one, and a wrong new ARN leaves nobody with access. Add the new administrator first and remove the old one only after the new one is proven.

**Steps:**
1. Add the new principal as a **new key** with `AmazonEKSClusterAdminPolicy` in `access_entries` (see [Add an IAM user or role](#procedure-add-an-iam-user-or-role), steps 1 to 4). Keep the old entry.
2. Sign in as the new principal and run [Configure kubectl for a cluster](#procedure-configure-kubectl-for-a-cluster). Do not continue until `kubectl auth can-i '*' '*'` prints `yes`.
3. Remove the old entry from `access_entries` ([Remove access](#procedure-remove-access)).

**Verify:**
```bash
aws eks list-access-entries --cluster-name petclinic-{env} --region eu-central-1
```
- Only the intended administrators are listed, and `kubectl` works as the new principal.

**Rollback:**
- Before step 3: remove the new key and apply again. After step 3: add the old entry back and apply a new saved plan.

### Procedure: Remove access

**When:** a person leaves, a role is retired, or an entry must be recreated (for example, after its IAM principal was deleted and recreated).
**Who:** infrastructure administrator with Terraform apply rights for the environment.
**Time:** 15 minutes.

**Steps:**
1. Delete the entry from `access_entries` in `terraform/environments/{env}/terraform.tfvars`. At least one administrator entry must remain; otherwise Terraform refuses the plan. Confirm another administrator works before removing an administrator.
2. Save a plan. Expect two resources to destroy per removed principal:
   ```bash
   PLAN_FILE="plan-$(date -u +%Y%m%dT%H%M%SZ).out"
   terraform -chdir=terraform/environments/{env} plan -input=false -out="$PLAN_FILE"
   ```
3. Review it, then apply that exact file:
   ```bash
   : "${PLAN_FILE:?run the plan step first in this shell}"
   terraform -chdir=terraform/environments/{env} apply "$PLAN_FILE"
   ```
4. To recreate an entry, add it back to `terraform.tfvars` and repeat steps 2 and 3.

**Verify:**
```bash
aws eks list-access-entries --cluster-name petclinic-{env} --region eu-central-1
```
- The removed principal is no longer listed, and its `kubectl` calls return `Unauthorized`.

**Rollback:**
- Add the entry back to `terraform.tfvars` and apply a new saved plan.

### Procedure: Update the operator CIDR

**When:** `kubectl` times out because an operator's public IP address changed, or an operator is added or removed.
**Who:** infrastructure administrator with Terraform apply rights for the environment.
**Time:** 10 minutes.

**Steps:**
1. Find the current public IPv4 address of the operator:
   ```bash
   curl -4 -s https://checkip.amazonaws.com
   ```
2. Set `public_access_cidrs` in `terraform/environments/{env}/terraform.tfvars`. The value **replaces the whole list**, so keep the CIDR of every operator who still needs access, for example `public_access_cidrs = ["<YOUR_IP>/32", "<COLLEAGUE_IP>/32"]`. `0.0.0.0/0` and an empty list are rejected by the module.
3. Save a plan, review it (expect only the cluster endpoint setting to change), and apply that exact file:
   ```bash
   PLAN_FILE="plan-$(date -u +%Y%m%dT%H%M%SZ).out"
   terraform -chdir=terraform/environments/{env} plan -input=false -out="$PLAN_FILE"
   : "${PLAN_FILE:?run the plan step first in this shell}"
   terraform -chdir=terraform/environments/{env} apply "$PLAN_FILE"
   ```
   Run the plan, review its output, and only then run the last two lines.

**Verify:**
```bash
aws eks describe-cluster --name petclinic-{env} --region eu-central-1 --query 'cluster.resourcesVpcConfig.publicAccessCidrs'
```
- The list shows the intended CIDRs, and `kubectl get nodes` works.

**Rollback:**
- Restore the previous value in `terraform.tfvars` and apply a new saved plan.

**Emergency without Terraform:** `aws eks update-cluster-config --name petclinic-{env} --region eu-central-1 --resources-vpc-config publicAccessCidrs=<YOUR_IP>/32` takes effect without Terraform, but it creates drift: the next Terraform apply reverts it unless `terraform.tfvars` is updated to match.

### Procedure: Recover when no administrator can access the cluster

**When:** the cluster was created with a wrong administrator ARN, or the only administrator principal was deleted.
**Who:** an IAM administrator of the AWS account, allowed to call the EKS access entry APIs. The AWS recovery guide ([How can I use the Amazon EKS access entry API to recover access to an EKS cluster?](https://repost.aws/knowledge-center/eks-api-recover-cluster-access)) lists these IAM actions: on the cluster `arn:aws:eks:eu-central-1:<ACCOUNT_ID>:cluster/petclinic-{env}`: `eks:ListAccessEntries`, `eks:CreateAccessEntry`, `eks:DescribeCluster` and `eks:UpdateClusterConfig` (the last one only matters if the authentication mode has to be changed; this cluster already uses `API_AND_CONFIG_MAP`); on `arn:aws:eks:eu-central-1:<ACCOUNT_ID>:access-entry/petclinic-{env}/*`: `eks:DeleteAccessEntry`, `eks:ListAssociatedAccessPolicies`, `eks:DisassociateAccessPolicy`, `eks:AssociateAccessPolicy`, `eks:UpdateAccessEntry` and `eks:DescribeAccessEntry`.
**Time:** 20 minutes.

**Steps:**
1. Find the role or user ARN that should become administrator (not a session ARN; see [How cluster access works](#how-cluster-access-works)).
2. Check that the cluster accepts access entries. The module sets `API_AND_CONFIG_MAP`:
   ```bash
   aws eks describe-cluster --name petclinic-{env} --region eu-central-1 --query 'cluster.accessConfig.authenticationMode'
   ```
3. Create the access entry and attach the administrator policy:
   ```bash
   aws eks create-access-entry --cluster-name petclinic-{env} --principal-arn <ADMIN_ARN> --type STANDARD --region eu-central-1
   aws eks associate-access-policy --cluster-name petclinic-{env} --principal-arn <ADMIN_ARN> --policy-arn arn:aws:eks::aws:cluster-access-policy/AmazonEKSClusterAdminPolicy --access-scope type=cluster --region eu-central-1
   ```
4. Sign in as that principal and run [Configure kubectl for a cluster](#procedure-configure-kubectl-for-a-cluster) to confirm access.
5. Bring Terraform back in line. Terraform cannot create an access entry that already exists. Choose one of these:
   - **Import** the manual entry and its policy association into Terraform state (see the `aws_eks_access_entry` and `aws_eks_access_policy_association` import sections of the AWS provider documentation for the exact ID formats). Then put the same principal in `access_entries` and run a saved plan: it must show no changes for the entries.
   - **Delete and recreate:** first put the correct administrator in `access_entries` in `terraform.tfvars` and save and review the plan. Then delete the manual entry and apply that plan straight away, in one sitting:
     ```bash
     aws eks delete-access-entry --cluster-name petclinic-{env} --principal-arn <ADMIN_ARN> --region eu-central-1
     : "${PLAN_FILE:?run the plan step first in this shell}"
     terraform -chdir=terraform/environments/{env} apply "$PLAN_FILE"
     ```
     If the apply fails, repeat step 3 at once to restore access, then fix the cause and retry.

**Verify:**
```bash
aws eks list-access-entries --cluster-name petclinic-{env} --region eu-central-1
kubectl get nodes
```
- The administrator principal is listed, `kubectl` works, and a new `terraform plan` shows no changes for the access entries.

**Rollback:**
- The manual entry may be the only way into the cluster until Terraform manages it, so do not delete it as a rollback. If the entry was created for the wrong principal, first make sure another administrator can run `kubectl`, then remove it with `aws eks delete-access-entry --cluster-name petclinic-{env} --principal-arn <WRONG_ARN> --region eu-central-1`.

### Procedure: Upgrade EKS add-on versions

**When:** the Kubernetes version of the cluster changes (`cluster_version`), or a pinned add-on version must be updated (security fix, new feature).
**Who:** infrastructure administrator with Terraform apply rights, and the IAM permissions `eks:DescribeAddonVersions` (step 1) and `eks:DescribeAddon` (verify step).
**Time:** 30 minutes per environment, plus the upgrade itself.

Add-ons are managed by Terraform with pinned versions (`addon_versions`): `vpc_cni`, `kube_proxy`, `coredns`, `metrics_server` and `aws_ebs_csi_driver`. Versions belong to one Kubernetes version, so re-check all five whenever `cluster_version` changes. Upgrade one Kubernetes minor version at a time. The `kube_proxy` version must start with `v<cluster_version>.`; the module refuses a mismatch.

**Steps:**
1. List the versions compatible with the target Kubernetes version. `default` marks the version AWS recommends. Repeat for each add-on (`vpc-cni`, `kube-proxy`, `coredns`, `metrics-server`, `aws-ebs-csi-driver`):
   ```bash
   aws eks describe-addon-versions --addon-name <ADDON_NAME> --kubernetes-version <TARGET_K8S_VERSION> --region eu-central-1 --query 'addons[].addonVersions[].{version:addonVersion,default:compatibilities[0].defaultVersion}' --output table
   ```
   With `--kubernetes-version`, the list should contain only compatibilities for that Kubernetes version (as in the AWS API examples). If the table shows versions that look wrong, run the command without `--query` and read the full JSON. AWS also publishes a "latest version" table per add-on in its EKS documentation (the module defaults come from there); the API output is authoritative.
2. Set the versions in `terraform/environments/{env}/terraform.tfvars` (`aws_ebs_csi_driver` is always required there):
   ```hcl
   addon_versions = {
     vpc_cni            = "<VPC_CNI_VERSION>"
     kube_proxy         = "<KUBE_PROXY_VERSION>"
     coredns            = "<COREDNS_VERSION>"
     metrics_server     = "<METRICS_SERVER_VERSION>"
     aws_ebs_csi_driver = "<EBS_CSI_VERSION>"
   }
   ```
3. Decide what the plan changes:
   - **Kubernetes version upgrade:** change `cluster_version` and `addon_versions.kube_proxy` **together in one plan**. The module refuses a plan that changes only one of them (the `kube_proxy` version must start with `v<cluster_version>.`). Terraform upgrades the control plane first and the add-ons after it, because the add-ons depend on the cluster. Change the other four add-on versions in the same plan, or in a second plan afterwards. The node group is upgraded last, as a separate step (ADR-0013; the node group version is not tracked automatically).
   - **Add-on update only (same Kubernetes version):** change only the add-on versions.
4. Save a plan, review it (expect only the changed add-ons and, for a Kubernetes version upgrade, the cluster), and apply that exact file:
   ```bash
   PLAN_FILE="plan-$(date -u +%Y%m%dT%H%M%SZ).out"
   terraform -chdir=terraform/environments/{env} plan -input=false -out="$PLAN_FILE"
   ```
   After reviewing the plan:
   ```bash
   : "${PLAN_FILE:?run the plan step first in this shell}"
   terraform -chdir=terraform/environments/{env} apply "$PLAN_FILE"
   ```

**Warnings:**
- Add-ons are applied with conflict resolution `OVERWRITE` on create and update, so a version change overwrites any hand-made change to that add-on in the cluster.
- Upgrading `vpc-cni` or `kube-proxy` restarts their pods on every node and can briefly disturb pod networking. Do it outside busy periods; prod only with approval.
- Applying waits up to 20 minutes per add-on (provider default) for it to become `ACTIVE`. A `DEGRADED` add-on is waited for, not failed at once; one that stays degraded (for example pods stuck `Pending` for lack of capacity) ends in a timeout error.
- If AWS upgraded the control plane automatically (upgrade policy `STANDARD`, ADR-0013), a plan that still has the old `cluster_version` proposes a **downgrade**, which EKS rejects. Do not apply it. Set `cluster_version` to the new version together with matching add-on versions and plan again.

**Verify:**
```bash
aws eks describe-addon --cluster-name petclinic-{env} --addon-name <ADDON_NAME> --region eu-central-1 --query 'addon.{status:status,version:addonVersion,issues:health.issues}'
kubectl get pods -n kube-system
```
- Each add-on is `ACTIVE` with the pinned version and no issues, and the `kube-system` pods are `Running`.
- For `metrics-server` (PETPLAT-72), `kubectl get apiservice v1beta1.metrics.k8s.io` shows `True`, and `kubectl top nodes` and `kubectl top pods -A` return values.

**Rollback:**
- Set the previous version in `terraform.tfvars` and apply a new saved plan. Downgrading across a minor version is not supported by some add-ons; check the add-on's release notes before relying on it.

### Procedure: Build and push service images to ECR (PETPLAT-21, PETPLAT-85)

Manual first-time build of the 8 service images. CI takes over later. Images are `linux/arm64` (Graviton nodes). Maven builds only the JARs; images are built with Docker Buildx, **not** the Maven `buildDocker` profile (that profile builds locally with the `springcommunity/` prefix and cannot push to ECR).

**When:** First-time image build for an environment, or a manual rebuild outside CI.
**Who:** DevOps engineer with ECR push access (push-capable AWS profile) and Docker.
**Time:** About 15-40 minutes on an x86 machine (arm64 images build under emulation).

**Prerequisites:** Java 17 (set `JAVA_HOME` for the shell only if it is not already set), Docker with Buildx (arm64 via QEMU on x86), and AWS credentials for the account.

**Steps:**
```bash
export AWS_PROFILE=petclinic-bootstrap AWS_REGION=eu-central-1
export JAVA_HOME="<path to JDK 17>"; export PATH="$JAVA_HOME/bin:$PATH"   # this shell only

# 1. Build JARs and run the tests (application repo, read-only otherwise)
cd ../spring-petclinic-microservices
./mvnw clean install
TAG=$(git rev-parse --short=7 HEAD)

# 2. Log in to ECR (--region optional, default eu-central-1)
cd ../petclinic-platform
scripts/ecr-login.sh

# 3. Build arm64 images and push (stops at the first failure)
scripts/build-push.sh --app-dir ../spring-petclinic-microservices --tag "$TAG" --env dev
```

`build-push.sh` runs, per service, `docker buildx build --platform linux/arm64 -f docker/Dockerfile --build-arg ARTIFACT_NAME=<jar name without .jar> --build-arg EXPOSED_PORT=<port> -t <account>.dkr.ecr.eu-central-1.amazonaws.com/petclinic-<env>/<service>:<tag> --push spring-petclinic-<service>/target`. The JAR name is discovered from `target/`, not assumed. The build context is the module's `target/` directory because the shared Dockerfile copies `${ARTIFACT_NAME}.jar` from the context root. `--service <name>` limits the run to one service.

**Verify:**
```bash
for s in config-server discovery-server api-gateway customers-service visits-service vets-service genai-service admin-server; do
  aws ecr describe-images --repository-name petclinic-{env}/$s --image-ids imageTag=$TAG --query 'imageDetails[0].imageTags'
  docker buildx imagetools inspect <account>.dkr.ecr.eu-central-1.amazonaws.com/petclinic-{env}/$s:$TAG | grep -i platform   # expect linux/arm64
done
```

- Each service shows its tag, and the platform is `linux/arm64`.

**Rollback:**
- Delete a bad tag with `aws ecr batch-delete-image --repository-name petclinic-{env}/<service> --image-ids imageTag=<tag>`, or push a corrected image under a new tag. Nothing is deployed by this procedure, so no cluster rollback is needed.

**Notes:**
- Dev repositories are MUTABLE, so re-pushing a tag silently overwrites it. Prod repositories are IMMUTABLE and reject a repeated tag.
- Never use `latest`. Use the application commit short SHA.
- The first arm64 build on an x86 machine runs under emulation and is slow.

### Rollback procedures (PETPLAT-54)

**DOCUMENTED — NOT YET TESTED.** None of the three procedures below has been run. The commands follow the documentation of the tools; check them in Dev before relying on them in Prod.

**Current state of the environment (as of 2026-12-10):**
- Dev workloads are now managed through Argo CD using the Helm chart (`helm/petclinic-service/` with `helm-values/{service}.yaml` and `helm-values/dev.yaml`), not the Kustomize overlay (`k8s/overlays/dev`). The `image.tag` values in `helm-values/{service}.yaml` therefore determine what Dev runs. Do not apply the Kustomize overlay to Dev: it would conflict with Argo CD.
- Argo CD v3.6.4 is installed on the Dev cluster and manages the eligible Dev applications (PETPLAT-112 to PETPLAT-114; see [argocd.md](argocd.md)). genai-service is not included while its Secret is missing. Prod is not deployed. Where a procedure below says Argo CD manages the service, that is now true for Dev. [The emergency procedure](#procedure-emergency-rollback-with-kubectl-rollout-undo) remains the fallback.
- **Historical note:** the tag-update pipeline (PETPLAT-49 and PETPLAT-50) has completed a successful run: GitHub Actions run `48247362564` succeeded on 2026-12-09. It produced commit `88415f8`, which updated only `helm-values/config-server.yaml` with image tag `ad6ed36`. This run validated the CI tag-update workflow only. It did not deploy to Kubernetes and did not test rollback.

**Which procedure:**

| Situation | Procedure |
|-----------|-----------|
| A bad image tag was committed to `helm-values/` and ArgoCD manages the service | [Roll back an image tag through Git](#procedure-roll-back-an-image-tag-through-git-gitops) (primary, permanent) |
| The bad version must be replaced before the Git change can be made, and ArgoCD manages the service | [Roll back with ArgoCD](#procedure-roll-back-with-argocd), then correct Git |
| ArgoCD is not working for the service, or the first two do not recover it | [Emergency rollback with kubectl rollout undo](#procedure-emergency-rollback-with-kubectl-rollout-undo) |

**Shared values files (read this first).** `helm-values/{service}.yaml` holds `image.tag` and is merged for **both** Dev and Prod. A commit that changes the tag changes the desired state of both environments:
- Dev auto-syncs, so it moves as soon as ArgoCD sees the commit.
- Prod uses manual sync, so it stays on its current version until someone syncs it. It then shows OutOfSync.
- You cannot roll back Prod only, or Dev only, by editing this file. A Git rollback changes what Dev would deploy and what Prod would deploy at its next sync.

**Before any rollback, verify that the rollback image exists.** Do not assume it does. Dev repositories are MUTABLE and Prod repositories are IMMUTABLE. The ECR module keeps only the newest `max_image_count` tagged images per repository and expires older ones (module default 10; the dev and prod roots set no override at the time of writing, so check the actual repository):

```bash
aws ecr describe-images --repository-name petclinic-{env}/<service> --image-ids imageTag=<GOOD_SHA> --query 'imageDetails[0].{tags:imageTags,pushed:imagePushedAt}'
```

- The command prints the tag and the push time. An `ImageNotFoundException` means the image is gone: pick a newer known-good SHA or rebuild.

**Limits of every rollback:** it restores the image only. It does not undo database or schema changes, or changes to ConfigMaps and Secrets. Tell the team that the line is held: a later build or a queued tag-update run can write a newer tag over your rollback.

### Procedure: Roll back an image tag through Git (GitOps)

**DOCUMENTED — NOT YET TESTED.** Requires ArgoCD to manage the service (true for the eligible Dev applications; not for Prod, which is not deployed).

**When:** a deployed image is bad and ArgoCD manages the service. This is the permanent fix, because Git stays the source of truth.
**Who:** DevOps engineer with push access to the platform repository. For Prod, also the person who approves the ArgoCD sync.
**Time:** about 10-15 minutes for Dev, and about 15 minutes plus approval for Prod (estimate, not measured; ArgoCD polls Git about every 3 minutes by default unless a webhook is configured, not verified for this installation).

**Steps:**
1. **Hold the line.** Ask the team to stop merging application changes. In the platform repository's Actions tab, cancel waiting runs of "Update Image Tags" so a queued run does not re-apply a bad tag.
2. **Find the last known-good SHA.** The tag-update commits are named `ci: update image tags to <sha> (<services>)`:
   ```bash
   git -C <PLATFORM_REPO_DIR> fetch origin
   git -C <PLATFORM_REPO_DIR> log --oneline -n 10 origin/main -- helm-values/<service>.yaml
   git -C <PLATFORM_REPO_DIR> show <COMMIT> -- helm-values/<service>.yaml
   ```
   Compare with what runs now (use your cluster context, as in [Configure kubectl for a cluster](#procedure-configure-kubectl-for-a-cluster)):
   ```bash
   CTX=arn:aws:eks:eu-central-1:<ACCOUNT_ID>:cluster/petclinic-{env}
   kubectl --context "$CTX" -n petclinic-{env} get deployment -l app.kubernetes.io/name=<service> -o jsonpath='{.items[*].spec.template.spec.containers[*].image}'
   ```
   Write down `<BAD_SHA>` (the bad tag), `<COMMIT>` (the commit that set it) and `<GOOD_SHA>`.
3. **Verify the image exists** with the `aws ecr describe-images` command above, for `<GOOD_SHA>`. Stop if it is missing.
4. **Change the tag in Git.** Use one option, on an up-to-date `main` of the platform repository:
   - **Option A, revert the tag-update commit.** It works cleanly only if that commit is the latest change to the file(s). It reverts **every service** that the commit changed. If only one of several services is bad, or if the revert conflicts, use option B.
     ```bash
     git -C <PLATFORM_REPO_DIR> switch main
     git -C <PLATFORM_REPO_DIR> pull --ff-only
     git -C <PLATFORM_REPO_DIR> revert --no-edit <COMMIT>
     ```
   - **Option B, corrective commit.** It sets the tag explicitly and touches only the files you choose (the same yq call the pipeline uses; requires yq v4):
     ```bash
     git -C <PLATFORM_REPO_DIR> switch main
     git -C <PLATFORM_REPO_DIR> pull --ff-only
     cd <PLATFORM_REPO_DIR> && TAG=<GOOD_SHA> yq -i '.image.tag = strenv(TAG)' helm-values/<service>.yaml
     git diff -- helm-values/<service>.yaml
     git add helm-values/<service>.yaml
     git commit -m "fix: roll back <service> image tag to <GOOD_SHA>"
     ```
     The diff must show only the `tag:` line. Stage by explicit path, never `git add .`.
5. **Push** (or open a pull request, if your team requires reviews): `git push origin main`.
6. **Verify the desired tag in Git:**
   ```bash
   git -C <PLATFORM_REPO_DIR> fetch origin
   git -C <PLATFORM_REPO_DIR> show origin/main:helm-values/<service>.yaml | yq '.image.tag'
   ```
   The output must be `<GOOD_SHA>`.
7. **Sync.**
   - **Dev:** ArgoCD auto-sync applies the commit. Watch `argocd app get <service>-dev` until it is Synced and Healthy. If it is not picked up after about 5 minutes, run `argocd app sync <service>-dev`.
   - **Prod:** manual sync. Review the change, get the approval, then:
     ```bash
     argocd app diff <service>-prod
     argocd app sync <service>-prod
     ```
     Prod has no auto-sync, so it does not move until you run this.

**Verify:**
```bash
argocd app get <service>-{env}
kubectl --context "$CTX" -n petclinic-{env} rollout status deployment -l app.kubernetes.io/name=<service> --timeout=300s
kubectl --context "$CTX" -n petclinic-{env} get deployment -l app.kubernetes.io/name=<service> -o jsonpath='{.items[*].spec.template.spec.containers[*].image}'
kubectl --context "$CTX" -n petclinic-{env} get pods -l app.kubernetes.io/name=<service>
```
- ArgoCD shows Synced and Healthy, the image ends in `:<GOOD_SHA>`, and the pods are Running and Ready. Then run your normal service checks.

**If the rollback fails:**
- **Image not found or `ImagePullBackOff`:** the image is not in ECR. Pick another SHA (step 3) and make a new corrective commit. Do not revert the rollback commit, because that restores the bad tag.
- **`git revert` conflicts:** abort it (`git revert --abort`) and use option B.
- **ArgoCD does not sync:** check `argocd app get <service>-{env}` for errors. Run a manual sync. If it still fails, use the ArgoCD procedure or the emergency procedure.
- **Service still unhealthy:** the image may not be the problem (configuration or database). Use the emergency procedure for immediate relief and investigate before changing more.

### Procedure: Roll back with ArgoCD

**DOCUMENTED — NOT YET TESTED.** Requires ArgoCD to manage the service (true for the eligible Dev applications; not for Prod, which is not deployed). It has not been run, and ArgoCD rollback has not been tested in this project.

**When:** the bad version must be replaced quickly and ArgoCD manages the service, most often Prod (manual sync). Always follow it with the Git rollback, because this procedure does not change Git.
**Who:** an ArgoCD user allowed to run the `rollback` action (RBAC is set up in PETPLAT-115). For Prod, the approver of the change.
**Time:** about 5-10 minutes (estimate, not measured).

**Limitations:**
- **ArgoCD does not allow a rollback while auto-sync is enabled.** Dev has auto-sync, so for Dev it must be switched off first, and switched on again afterwards.
- A rollback can only go to a revision in the application's history, which is limited by the revision history limit.
- **Git is not changed.** After the rollback Git still holds the bad tag and the application shows OutOfSync. If auto-sync is re-enabled, or anyone syncs, the bad tag is deployed again. Correct Git with the [GitOps procedure](#procedure-roll-back-an-image-tag-through-git-gitops) **before** re-enabling auto-sync.
- It applies to one Application, that is one service in one environment.

**Steps:**
1. Open the ArgoCD UI or the CLI session:
   ```bash
   kubectl --context "$CTX" port-forward svc/argocd-server -n argocd 8443:443   # leave running in a second terminal
   argocd login localhost:8443
   ```
   Use your own account. Do not paste passwords into shared channels.
2. **Find the previous healthy sync.** List the history and look at the Git revision of each entry:
   ```bash
   argocd app history <service>-{env}
   git -C <PLATFORM_REPO_DIR> show <REVISION>:helm-values/<service>.yaml | yq '.image.tag'
   ```
   Choose the history `<ID>` whose tag is `<GOOD_SHA>`, and verify that `<GOOD_SHA>` exists in ECR (command in [Rollback procedures](#rollback-procedures-petplat-54)). In the UI: open the application, then History and Rollback.
3. **Dev only: disable auto-sync.** Check the exact flag for your ArgoCD version with `argocd app set --help` first:
   ```bash
   argocd app set <service>-dev --sync-policy none
   ```
4. **Roll back** to the chosen history ID (without an ID, ArgoCD goes back to the previous version), or in the UI use Rollback on the chosen history entry:
   ```bash
   argocd app rollback <service>-{env} <ID>
   ```
5. **Correct Git now.** Follow the GitOps procedure so that Git holds `<GOOD_SHA>`.
6. **Dev only: restore auto-sync after the Git fix is merged and verified.** Restore the policy defined for Dev in the specification, with prune and self-heal:
   ```bash
   argocd app set <service>-dev --sync-policy automated --auto-prune --self-heal
   ```

**Verify:**
```bash
argocd app get <service>-{env}
kubectl --context "$CTX" -n petclinic-{env} get deployment -l app.kubernetes.io/name=<service> -o jsonpath='{.items[*].spec.template.spec.containers[*].image}'
kubectl --context "$CTX" -n petclinic-{env} rollout status deployment -l app.kubernetes.io/name=<service> --timeout=300s
```
- The Application is Healthy at the chosen history ID, the image ends in `:<GOOD_SHA>`, and the rollout completes. Until step 5 is done it is expected to show OutOfSync.

**If the rollback fails:**
- **"Auto-sync is enabled" error:** disable it (step 3) and retry.
- **ID not in the history:** use the GitOps procedure instead.
- **Pods unhealthy after the rollback:** use the emergency procedure, then investigate.
- **Dev left with auto-sync off:** restore it (step 6) once Git is correct. Check with `argocd app get <service>-dev`.

### Procedure: Emergency rollback with kubectl rollout undo

**DOCUMENTED — NOT YET TESTED.** Emergency fallback only. Dev is now managed by Argo CD from the Helm chart, so use the GitOps procedure first. Argo CD self-heal may undo this change (see below).

**When:** a bad rollout needs immediate relief and ArgoCD is not working, or the other procedures cannot act fast enough. Do not use it as the normal rollback.
**Who:** a cluster administrator with an access entry. For Prod, get explicit approval first.
**Time:** about 2-5 minutes (estimate, not measured).

**What ArgoCD will do to this change (once ArgoCD manages the service):** `rollout undo` changes the live Deployment but not Git. ArgoCD may reconcile it:
- **Dev (auto-sync with self-heal):** ArgoCD can put the Git state back, that is the bad tag, typically within minutes. Disable auto-sync for the Application first (step 3 of the [ArgoCD procedure](#procedure-roll-back-with-argocd)), and correct Git afterwards.
- **Prod (manual sync):** nothing is reverted automatically, and the Application shows OutOfSync. The next manual sync would deploy the Git state again.
- Kubernetes keeps only a limited number of previous revisions per Deployment (the chart sets no `revisionHistoryLimit`, so the Kubernetes default applies).

**Steps:**
```bash
CTX=arn:aws:eks:eu-central-1:<ACCOUNT_ID>:cluster/petclinic-{env}
kubectl --context "$CTX" -n petclinic-{env} get deployments -l app.kubernetes.io/name=<service>
kubectl --context "$CTX" -n petclinic-{env} rollout history deployment/<deployment>
kubectl --context "$CTX" -n petclinic-{env} rollout history deployment/<deployment> --revision=<N>
kubectl --context "$CTX" -n petclinic-{env} rollout undo deployment/<deployment>
kubectl --context "$CTX" -n petclinic-{env} rollout status deployment/<deployment> --timeout=180s
```
- `<deployment>` is the Deployment name printed by the first command. The `--revision=<N>` call shows the image of a revision, so check it before the undo. Without `--to-revision=<N>`, the undo goes back one revision; add it to choose another.

**Verify:**
```bash
kubectl --context "$CTX" -n petclinic-{env} get pods -l app.kubernetes.io/name=<service>
kubectl --context "$CTX" -n petclinic-{env} get deployment/<deployment> -o jsonpath='{.spec.template.spec.containers[*].image}'
kubectl --context "$CTX" -n petclinic-{env} logs deployment/<deployment> --tail=50
```
- The rollout status says "successfully rolled out", the pods are Running and Ready, and the image is the previous known-good one. Then run your normal service checks. If ArgoCD manages the service, apply the GitOps procedure so Git matches.

**If the rollback fails:**
- **Pods not Ready or `ImagePullBackOff`:** look at `kubectl describe pod`. The previous image may have expired from ECR; verify it exists (command in [Rollback procedures](#rollback-procedures-petplat-54)).
- **No previous revision:** there is nothing to undo to. Dev is managed by Argo CD from the Helm chart, so do not re-apply the Kustomize overlay (`k8s/overlays/dev`): it is no longer what Dev runs and would conflict with Argo CD. Use the [GitOps procedure](#procedure-roll-back-an-image-tag-through-git-gitops) to set `image.tag` to a known-good `<GOOD_SHA>` that exists in ECR (command in [Rollback procedures](#rollback-procedures-petplat-54)).
- **Undo was reverted by ArgoCD:** pause auto-sync (see above) and repeat.
- Do not retry in a loop. Investigate first.

### Rollback test plan (outstanding PETPLAT-54 criterion)

The acceptance criterion "Rollback tested: deploy bad image → git revert → ArgoCD syncs → service recovered" is **not met**: nothing here has been tested. The same test is a criterion of PETPLAT-116, so one run can serve both.

**Preconditions:**
- **Satisfied:** the tag-update pipeline has completed a successful run (PETPLAT-49, PETPLAT-50): GitHub Actions run `48247362564` succeeded on 2026-12-09. This validated the CI tag-update workflow only; it did not deploy to Kubernetes or test rollback.
- **Satisfied:** Argo CD v3.6.4 is installed (PETPLAT-112).
- **Satisfied:** the Dev Applications are configured (PETPLAT-113); genai-service is excluded while its Secret is missing.
- **Outstanding:** the Dev cluster is healthy at test time.
- **Outstanding:** the end-to-end rollback test itself (the steps below) has not been run.

Run in **Dev only**, on one service chosen with the team.

**Steps:**
1. Record the current healthy tag `<GOOD_SHA>` and confirm the service is Synced and Healthy.
2. Through an approved change in the application repository, produce an image that fails its readiness probe, and let the pipeline commit its tag.
3. Observe that ArgoCD syncs the bad tag and the service becomes unhealthy or the rollout stalls.
4. Follow the GitOps procedure (option A, `git revert` of the tag-update commit). Record the start and end times.
5. Confirm the service is Synced and Healthy on `<GOOD_SHA>`.
6. Optional: repeat with the ArgoCD procedure, including disabling and restoring Dev auto-sync.
7. Write the results into this runbook (times, problems, corrected commands), replace the "not yet tested" labels, and only then update the Jira checkboxes.

## Warning: node rolling replacement

Any change to the launch template rolls every worker node, one at a time (`update_config.max_unavailable = 1`). This includes changes to `tags` in `terraform.tfvars`, because the tags are copied into the launch template `tag_specifications` (`terraform/modules/eks/main.tf`). Before applying, check the plan for `aws_launch_template.node` and `aws_eks_node_group.this` changes, and schedule tag changes like any node change.

## Database initialization (PETPLAT-24)

The shared `petclinic` database on RDS is initialized by the services themselves at startup (Spring Boot SQL init with the `mysql` profile); there is no separate migration step. Script locations, initialization order, datasource environment variables, the check for the seven tables and known limitations are in [database-initialization.md](database-initialization.md). Status (2026-11-25): in dev, the three `schema.sql` scripts were run manually in order and the seven tables exist with zero rows (`data.sql` was not run); prod is not initialized. Database connectivity and authentication were verified from a test pod, not from an application service, so application-service connectivity is unverified until the services are deployed (PETPLAT-48) and the check is carried out explicitly. The Kubernetes Secret and ConfigMap are created in later stories (PETPLAT-35, PETPLAT-39 to PETPLAT-41, PETPLAT-48).

## DNS and Ingress (E-6)

Dev only. Design, DNS record details, costs and deviations: [ADR-0016](adr/0016-dns-delegation-and-alb-record.md). **Status (2026-11-26): the code exists; nothing below has been run.**

Run all commands from the repository root in Git Bash or WSL with `export AWS_PROFILE=petclinic-bootstrap`. Every Terraform step uses this pattern: save a plan, review it, then apply that exact file.

```bash
terraform -chdir=terraform/environments/dev init -input=false -backend-config="bucket=petclinic-terraform-state-<ACCOUNT_ID>"
PLAN_FILE="plan-$(date -u +%Y%m%dT%H%M%SZ).out"
terraform -chdir=terraform/environments/dev plan -input=false -out="$PLAN_FILE"
```

After reviewing the plan:

```bash
: "${PLAN_FILE:?run the plan step first in this shell}"
terraform -chdir=terraform/environments/dev apply "$PLAN_FILE"
```

`init` is needed once, to register the new modules.

### Procedure: Create the DNS zone, certificate and controller role (PETPLAT-28, PETPLAT-29, PETPLAT-32)

**When:** first deployment of E-6, after approval of its cost.
**Who:** infrastructure administrator with Terraform apply rights for dev.
**Time:** 15 minutes.

**Steps:**
1. Check the AWS credit balance ([ADR-0016, Cost](adr/0016-dns-delegation-and-alb-record.md#cost)). If `terraform/environments/dev/errored.tfstate` exists, find out why and confirm the remote state is correct before planning. Do not delete the file as part of this procedure.
2. Keep `wait_for_certificate_validation` and `create_alb_record` unset or `false`.
3. Plan. Expect six resources to add: the zone, the certificate, one validation record, the IAM policy, the role and its attachment. A changed `public_access_cidrs` also shows as a cluster update. Stop on anything else, in particular any destroy or replacement.
4. Apply the saved plan.

**Verify:**
```bash
terraform -chdir=terraform/environments/dev output dns_zone_name_servers
terraform -chdir=terraform/environments/dev output -raw lb_controller_role_arn
```

**Rollback:**
- Remove the two module calls, their outputs and `alb-dns.tf`, then plan and apply. Only before NS records point at the zone.

### Procedure: Delegate the subdomain and validate the certificate

**When:** after the zone exists.
**Who:** domain owner (DNS panel) and infrastructure administrator.
**Time:** 20 minutes, plus up to a day of DNS caching.

**Steps:**
1. Add the NS records as described in [ADR-0016, DomainKing NS records](adr/0016-dns-delegation-and-alb-record.md#domainking-ns-records).
2. Wait until this lists the Route 53 name servers:
   ```bash
   nslookup -type=NS petclinic-dev.tonettech.name.ng 8.8.8.8
   ```
3. Set `wait_for_certificate_validation = true` in `terraform/environments/dev/terraform.tfvars`, plan (expect one resource to add) and apply.

**Verify:**
```bash
aws acm describe-certificate --region eu-central-1 --query 'Certificate.Status' --certificate-arn "$(terraform -chdir=terraform/environments/dev output -raw acm_certificate_arn)"
```
- Prints `ISSUED`.

**Rollback:**
- If the apply times out, check the NS records, then plan and apply again. Remove the NS records to undo the delegation.

### Procedure: Install the AWS Load Balancer Controller (PETPLAT-29)

**When:** after the IAM role exists. Also for upgrades (change the pinned version, checksum and `iam_policy.json` together).
**Who:** administrator with an EKS access entry.
**Time:** 10 minutes.

**Prerequisites:** AWS CLI v2, `kubectl`, Helm 3 or later in the same shell (Git Bash and WSL each need their own tools and kubeconfig). Your public IP is in `public_access_cidrs` ([Update the operator CIDR](#procedure-update-the-operator-cidr)).

**Steps:**
```bash
aws eks update-kubeconfig --name petclinic-dev --region eu-central-1
bash scripts/install-lb-controller.sh
```
`update-kubeconfig` also makes this the current context. The script itself always passes the context explicitly and never switches it; on your machine it only adds or updates the `eks` Helm repository entry.

**Verify:**
```bash
CTX=arn:aws:eks:eu-central-1:<ACCOUNT_ID>:cluster/petclinic-dev
kubectl --context "$CTX" -n kube-system get deployment aws-load-balancer-controller
kubectl --context "$CTX" get ingressclass alb
kubectl --context "$CTX" -n kube-system logs deployment/aws-load-balancer-controller --tail=50
```
- One replica is ready, the IngressClass exists and the log has no `AccessDenied`.
- PETPLAT-29 also asks for proof that an ALB can be created. That needs a temporary Deployment, Service and Ingress in a throwaway namespace. It creates a billed ALB: get approval, and delete the Ingress and wait for the ALB to disappear before deleting the namespace.

**Rollback:**
- Delete all Ingresses and wait for their load balancers to be removed, then `helm uninstall aws-load-balancer-controller -n kube-system --kube-context "$CTX"`. The CRDs stay.

### Procedure: Create the Ingress and the alias record (PETPLAT-30, PETPLAT-31)

**When:** only after E-8 has deployed namespace `petclinic-dev` and Service `api-gateway`, the certificate is `ISSUED` and the controller is healthy.
**Who:** administrator with an EKS access entry and Terraform apply rights.
**Time:** 20 minutes.

**Steps:**
1. Apply the Ingress. This starts ALB charges.
   ```bash
   CTX=arn:aws:eks:eu-central-1:<ACCOUNT_ID>:cluster/petclinic-dev
   kubectl --context "$CTX" apply -f k8s/base/ingress/ingress.yaml
   ```
2. Wait for the ALB (the second command fails until the ALB exists; check the Ingress events if it keeps failing):
   ```bash
   kubectl --context "$CTX" -n petclinic-dev describe ingress api-gateway
   aws elbv2 wait load-balancer-available --names petclinic-dev-alb --region eu-central-1
   ```
3. Set `create_alb_record = true` in `terraform.tfvars`, plan (expect one record to add) and apply.

**Verify:**
```bash
curl -sI http://petclinic-dev.tonettech.name.ng/
curl -sI https://petclinic-dev.tonettech.name.ng/
```
- HTTP returns a redirect to HTTPS; HTTPS returns a successful response with a valid certificate.

**Rollback:**
- Set `create_alb_record = false` and apply **first**, then `kubectl --context "$CTX" delete -f k8s/base/ingress/ingress.yaml`.

### Teardown

Before stopping for a long period or destroying dev, follow [ADR-0016, Teardown order](adr/0016-dns-delegation-and-alb-record.md#teardown-order). `scripts/stop-env.sh` leaves the ALB running and billed.

## IAM least privilege (PETPLAT-68)

Dev only. Read-only review of 2026-12-17. No IAM permission was changed. Prod is not deployed and its roles are not assessed.

**Status labels:** **Verified** = checked against live AWS or the code. **Pending** = a change or decision is outstanding. **Not assessed** = not checked; do not assume it passes.

Related: [IRSA Roles (spec)](technical-spec.md#irsa-roles), [ADR-0016](adr/0016-dns-delegation-and-alb-record.md), [ADR-0017](adr/0017-secrets-management-external-secrets.md), [GitHub Actions OIDC](github-actions-oidc.md)

### Verified configuration

#### Reviewed role inventory

These are the six project roles that were reviewed. They are not necessarily the complete scope of PETPLAT-68.

| Role | Purpose | Trusted by | Policies | Module |
|------|---------|------------|----------|--------|
| `petclinic-dev-eks-cluster-role` | EKS control plane | `eks.amazonaws.com` | `AmazonEKSClusterPolicy` | `terraform/modules/eks/` |
| `petclinic-dev-eks-node-role` | Worker nodes | `ec2.amazonaws.com` | `AmazonEKSWorkerNodePolicy`, `AmazonEKS_CNI_Policy`, `AmazonEC2ContainerRegistryReadOnly` | `terraform/modules/eks/` |
| `petclinic-dev-ebs-csi-role` | EBS volumes | Service account `kube-system/ebs-csi-controller-sa` | `AmazonEBSCSIDriverPolicy` | `terraform/modules/eks/` |
| `petclinic-dev-eso-role` | External Secrets Operator | Service account `external-secrets/external-secrets-sa` | Inline, secrets read | `terraform/modules/eso/` |
| `petclinic-dev-lb-controller-role` | AWS Load Balancer Controller | Service account `kube-system/aws-load-balancer-controller` | Customer managed | `terraform/modules/lb-controller/` |
| `petclinic-github-actions-role` | CI image push | GitHub OIDC, one repository and branch | Inline, ECR push | `terraform/modules/github-oidc/` |

The three service account trusts and the GitHub trust are pinned to one subject and the `sts.amazonaws.com` audience. No bastion role was found. The Karpenter role was created for dev by PETPLAT-73 (see [Karpenter](#karpenter-node-autoscaling-petplat-73)); the ArgoCD role in the spec has not been created.

#### Permission scope and justification

| Role | Scope | Justification |
|------|-------|---------------|
| Cluster | AWS managed; all 3 statements use `Resource: "*"` | Required by the spec for the EKS control plane |
| Node | AWS managed; includes `Resource: "*"` | Node registration, pod networking, image pulls |
| EBS CSI | AWS managed; only the read-only `Describe*` statement uses `Resource: "*"` | Required by the spec and PETPLAT-84 |
| External Secrets | `GetSecretValue`, `DescribeSecret` on the exact ARN of `petclinic/dev/rds-credentials` | Sync of the database credentials |
| Load balancer controller | No wildcard actions; 7 of 11 statements use `Resource: "*"` | Manages the ALB for the Ingress |
| GitHub Actions | Push actions on the 8 `petclinic-dev` repositories; `GetAuthorizationToken` on `*` | CI pushes images; the login action has no resource-level permission |

None of the six roles has a wildcard action (`*` or `service:*`). IAM Access Analyzer `validate-policy` returned no findings for the External Secrets, GitHub Actions and controller policies.

#### AWS Load Balancer Controller

The policy is the upstream v3.6.3 policy with security group, WAF and Shield writes removed. These permissions remain broad (see [ADR-0016, Remaining broad permissions](adr/0016-dns-delegation-and-alb-record.md#remaining-broad-permissions)):

- Listener and rule create, modify and delete, listener certificates and rule priorities: `*` with no condition, so any load balancer in the account.
- `RegisterTargets`, `DeregisterTargets`: any target group, no condition.
- `AddTags`, `RemoveTags` on listeners and rules: no condition.

AWS access data shows use of ACM, EC2, ELB and IAM permissions, and none of `cognito-idp`, `shield`, `waf-regional` or `wafv2`. WAF and Shield are disabled in the Helm values. Absence of use does not prove a permission is unneeded.

#### GitHub Actions OIDC and External Secrets

- GitHub Actions: CloudTrail lookup showed `PutImage` by this role and no `BatchGetImage`. AWS documents `ecr:BatchGetImage` as part of the push policy. See [GitHub Actions OIDC, Permissions](github-actions-oidc.md#3-permissions).
- External Secrets: access data shows `GetSecretValue` in use, and the secret synced on schedule on 2026-12-17. A new secret needs its ARN added to the role before it can sync.

#### Node role, VPC CNI and EBS CSI

- Node role: has the three managed policies the module requires. Access data shows image pull and network interface actions in use, and no `eks` or `eks-auth` use.
- Nodes require IMDSv2 with hop limit 1, which keeps ordinary pods from the node role.
- VPC CNI: the add-on has no role of its own and uses the node role.
- EBS CSI: the role has no Secrets Manager access and no wildcard actions. Apart from the `Describe*` statement, its permissions are limited to volume, snapshot and instance ARN patterns that are not tied to one cluster in every statement. Access data shows volume create, attach, detach and describe actions.

### Recommendations (pending, not applied)

| Recommendation | Note |
|----------------|------|
| Keep `ecr:BatchGetImage` on the GitHub Actions role | Documented by AWS for image push |
| Narrow the controller's listener and rule permissions | Whether a cluster-tag condition works is not assessed |
| Remove the unused Cognito, WAF and Shield reads | Cognito only if no Ingress will use it |
| Use `AmazonEC2ContainerRegistryPullOnly` on the node role | Narrower than the ReadOnly policy |
| Give the VPC CNI its own IRSA role, then remove `AmazonEKS_CNI_Policy` from the node role | Changes pod networking |

Apply any permission change with a saved Terraform plan and a way back to the previous policy.

### Pending decisions

1. Accept the controller's `Resource: "*"` exception, or narrow it? ADR-0016 says it needs approval; no approval is recorded here.
2. Do identities outside these six roles fall within PETPLAT-68?
3. Are the EBS CSI policy's account-wide ARN patterns acceptable for an AWS managed policy that the spec requires?
4. Which of the recommendations above are adopted?

Account-level access hardening is **Pending**. Its details are not recorded in this repository.

### Not assessed

- `simulate-principal-policy` on any role.
- `validate-policy` on the AWS managed policies.
- Controller logs for `AccessDenied`.
- Prod roles.

### Acceptance status

| Criterion | Status | Detail |
|-----------|--------|--------|
| No wildcard actions | **Pending** | Verified for the six reviewed roles; the full scope is undecided |
| No wildcard resources where avoidable | **Pending** | Controller exception open; whether the AWS managed policies' scopes are avoidable is not assessed |
| Node role has only required managed policies | **Pending** | Required three attached; narrower image policy not decided |
| IRSA roles scoped to specific resources | **Pending** | External Secrets is scoped to one secret; controller is broad; EBS CSI scope not yet judged (decision 3) |
| No bastion IAM role | **Verified** | None found |
| All policies documented with justification | **Pending** | This section awaits review |

## AWS Budget alerts (PETPLAT-75)

One account-wide budget (not per `{env}`): `petclinic-new-account-monthly-budget`, $5 USD a month, credits and refunds excluded. Its full configuration is in the [spec, Budget Alerts](technical-spec.md#budget-alerts).

**This approach does not satisfy the PETPLAT-75 acceptance criterion "Terraform resource for AWS Budget".** The budget stays outside Terraform: do not import it, and do not create a second one.

**Why only notification operations:** `create-notification` sends a notification and its subscribers, not the budget definition. [`UpdateBudget`](https://docs.aws.amazon.com/aws-cost-management/latest/APIReference/API_budgets_UpdateBudget.html) sends a whole new definition, so an incomplete one could replace the credit and refund filter or change the $5 limit. Do not run `aws budgets update-budget`, and do not edit the budget in the console, as part of this procedure.

| Target (greater than, % of $5) | Status on 2026-12-17 | Email subscribers |
|--------------------------------|----------------------|-------------------|
| Actual 50% | Created and verified | 1 |
| Actual 80% | Created and verified | 1 |
| Actual 85% | Existing, verified | 1 |
| Actual 100% | Existing, verified | 1 |
| Forecasted 100% | Existing, verified | 1 |

The 50% and 80% notifications were created on 2026-12-17. The $5 monthly budget and its credit and refund exclusions are unchanged. **Email delivery has not been independently confirmed.** Acceptance status, including the unmet Terraform and configurable threshold criteria, is in the [spec, Budget Alerts](technical-spec.md#budget-alerts).

Five targets is the most to plan for: the [AWS Budgets FAQ](https://aws.amazon.com/aws-cost-management/aws-budgets/faqs/) allows five alerts per budget, although the [API reference](https://docs.aws.amazon.com/aws-cost-management/latest/APIReference/API_budgets_Notification.html) says ten.

### Procedure: Verify the budget and its alerts

**When:** before and after any alert change, and when an expected alert email did not arrive.
**Who:** an IAM principal with `budgets:ViewBudget`.
**Time:** about 2 minutes.

**Steps:**

1. Set the variables (the account ID is read, never typed or committed):
   ```bash
   export AWS_PROFILE=<PROFILE>
   BUDGET_NAME=petclinic-new-account-monthly-budget
   ACCOUNT_ID="$(aws sts get-caller-identity --query Account --output text | tr -d '\r')"
   ```
2. Describe the budget:
   ```bash
   aws budgets describe-budget --account-id "$ACCOUNT_ID" --budget-name "$BUDGET_NAME" \
     --query 'Budget.{Limit:BudgetLimit,TimeUnit:TimeUnit,Metrics:Metrics,Filter:FilterExpression}'
   ```
3. List the notifications:
   ```bash
   aws budgets describe-notifications-for-budget --account-id "$ACCOUNT_ID" --budget-name "$BUDGET_NAME" --output table
   ```
4. List the subscribers of one notification. Change `NotificationType` and `Threshold` to match a row from step 3. The output contains email addresses: do not paste it into tickets, pull requests or logs.
   ```bash
   aws budgets describe-subscribers-for-notification --account-id "$ACCOUNT_ID" --budget-name "$BUDGET_NAME" \
     --notification NotificationType=ACTUAL,ComparisonOperator=GREATER_THAN,Threshold=85,ThresholdType=PERCENTAGE
   ```

Or run `scripts/budget-alerts.sh check`, which does the same without printing addresses and exits with status 1 if a target is missing.

**Verify:**

- Limit `5.0` `USD`, monthly, metric `UnblendedCost`.
- The filter is `Not` > `RECORD_TYPE` in `Credit`, `Refund`.
- Each target you expect is listed with at least one subscriber. The CLI does not show whether email arrives: confirm that in the recipient's inbox.

**Rollback:** not needed, these commands are read-only.

### Procedure: Create the missing budget notifications

**When:** a target in the table above is missing. **This changes AWS: get approval first.**
**Who:** an IAM principal with `budgets:ViewBudget` and `budgets:ModifyBudget`.
**Time:** about 5 minutes.

If spend is already above a new threshold, expect an alert email soon after it is created.

**Steps:**

1. Set the variables from the verify procedure, and save the current definition outside the repository:
   ```bash
   aws budgets describe-budget --account-id "$ACCOUNT_ID" --budget-name "$BUDGET_NAME" \
     --query 'Budget.[BudgetLimit,TimeUnit,TimePeriod,FilterExpression,Metrics]' > ~/budget-before.json
   ```
2. Enter the recipient address without saving it in a file or in shell history:
   ```bash
   read -r -p "Alert email: " BUDGET_ALERT_EMAIL
   export BUDGET_ALERT_EMAIL
   ```
3. Create the notifications. Either run the script, which creates only what is missing and asks for confirmation:
   ```bash
   scripts/budget-alerts.sh add
   ```
   or run one command per missing target (here actual 50% and 80%):
   ```bash
   for THRESHOLD in 50 80; do
     aws budgets create-notification --account-id "$ACCOUNT_ID" --budget-name "$BUDGET_NAME" \
       --notification "NotificationType=ACTUAL,ComparisonOperator=GREATER_THAN,Threshold=$THRESHOLD,ThresholdType=PERCENTAGE" \
       --subscribers "SubscriptionType=EMAIL,Address=$BUDGET_ALERT_EMAIL"
   done
   ```
   For a forecast target use `NotificationType=FORECASTED`.

**Verify:**

1. The definition did not change (no output from `diff`):
   ```bash
   aws budgets describe-budget --account-id "$ACCOUNT_ID" --budget-name "$BUDGET_NAME" \
     --query 'Budget.[BudgetLimit,TimeUnit,TimePeriod,FilterExpression,Metrics]' | diff ~/budget-before.json -
   ```
2. `scripts/budget-alerts.sh check` reports all five targets present.
3. Record the new status in the table above and in the [spec](technical-spec.md#budget-alerts).

**Rollback:** delete only the notification you created (its subscribers go with it), then run the verify procedure again:

```bash
aws budgets delete-notification --account-id "$ACCOUNT_ID" --budget-name "$BUDGET_NAME" \
  --notification NotificationType=ACTUAL,ComparisonOperator=GREATER_THAN,Threshold=50,ThresholdType=PERCENTAGE
```

## Karpenter node autoscaling (PETPLAT-73)

Dev only. Karpenter 1.14.5 creates and removes extra nodes outside the managed node group. Design, IAM, limits and open items are in [ADR-0018](adr/0018-karpenter-installation-and-iam.md). Terraform creates the IAM role, instance profile, queue and rules (`terraform/modules/karpenter/`); the scripts and manifests below install the rest (`k8s/platform/karpenter/`).

**Limits:** the NodePool allows 2 vCPU and 4Gi, On-Demand only, and its taint `petclinic.io/karpenter=dedicated:NoSchedule` keeps application pods off. A Karpenter node uses the last vCPUs of the 8 vCPU On-Demand quota, so a node group rolling update cannot run at the same time.

### Procedure: Install or upgrade Karpenter (PETPLAT-73)

**When:** first install, or after changing the version, checksums or `k8s/platform/karpenter/values.yaml`.
**Who:** infrastructure administrator with the `petclinic-bootstrap` profile and cluster access (see [Update the operator CIDR](#procedure-update-the-operator-cidr)).
**Time:** 5 minutes.

**Steps:**
1. Apply the dev Terraform environment so the role, instance profile, queue and rules exist (saved plan first).
2. Install the CRDs and the controller:
   ```bash
   scripts/install-karpenter.sh
   ```
3. Allow Karpenter to create nodes by applying the node class and NodePool:
   ```bash
   scripts/install-karpenter.sh --nodepool
   ```

**Verify:**
```bash
kubectl -n kube-system get deployment karpenter
kubectl get ec2nodeclass,nodepool
kubectl -n kube-system logs deployment/karpenter | grep -ciE 'AccessDenied|UnauthorizedOperation'
```
- The deployment is 1/1, both objects are `Ready`, and the count is 0.

**Rollback:**
- Follow [Remove Karpenter nodes](#procedure-remove-karpenter-nodes-before-stop-or-environment-teardown) first, then `helm uninstall karpenter karpenter-crd -n kube-system`.

### Procedure: Test Karpenter scaling

**When:** after an install or upgrade, to prove provisioning and consolidation.
**Who:** infrastructure administrator.
**Time:** 10 minutes. A `t4g.medium` runs for a few minutes (about $0.04 per hour).

**Steps:**
1. Check that no managed node has about 2500Mi of unrequested memory (the pod must not fit):
   ```bash
   kubectl describe nodes | grep -E '^Name:|memory  '
   ```
2. Create the test namespace and a deployment with 0 replicas, then scale it to 1:
   ```bash
   kubectl apply -f k8s/platform/karpenter/scale-test.yaml
   kubectl -n karpenter-test scale deployment/scale-test --replicas=1
   kubectl -n karpenter-test wait --for=condition=Available deployment/scale-test --timeout=420s
   ```
3. Remove the workload; Karpenter then removes its empty node:
   ```bash
   kubectl delete -f k8s/platform/karpenter/scale-test.yaml
   ```

**Verify:**
```bash
kubectl get nodeclaims -o wide
kubectl -n kube-system logs deployment/karpenter | grep -E 'created nodeclaim|disrupting node|deleted nodeclaim'
aws ec2 describe-instances --region eu-central-1 --filters "Name=tag-key,Values=karpenter.sh/nodepool" "Name=instance-state-name,Values=pending,running,stopping" --query 'Reservations[].Instances[].InstanceId' --output text
```
- During the test one NodeClaim exists and the log shows `created nodeclaim`. About 1 to 2 minutes after step 3 the log shows `disrupting node(s)` with `Empty`, then `deleted nodeclaim`, and the last command prints nothing.

**Rollback:**
- Never terminate the instance directly. Delete the namespace if step 3 was skipped, and if the node stays, follow [Remove Karpenter nodes](#procedure-remove-karpenter-nodes-before-stop-or-environment-teardown).

### Procedure: Remove Karpenter nodes before stop or environment teardown

**When:** before destroying the environment with Terraform, before uninstalling Karpenter, and whenever `scripts/stop-env.sh dev` cannot reach the cluster. The stop script does this itself and stops before changing anything if an instance stays up.
**Who:** infrastructure administrator.
**Time:** 5 minutes.

**Steps:**
1. Delete the NodePools while the controller is running, so it drains and terminates its nodes:
   ```bash
   kubectl delete nodepools.karpenter.sh --all --wait=true --timeout=10m
   ```

**Verify:**
```bash
kubectl get nodeclaims
aws ec2 describe-instances --region eu-central-1 --filters "Name=tag-key,Values=karpenter.sh/nodepool" "Name=instance-state-name,Values=pending,running,stopping,stopped" --query 'Reservations[].Instances[].InstanceId' --output text
```
- Both print nothing. Karpenter nodes are not part of the node group, so scaling the node group to 0 does not stop them, and they keep billing.

**Rollback:**
- `scripts/install-karpenter.sh --nodepool` recreates the node class and NodePool. `scripts/start-env.sh dev` does the same after a stop.

### Karpenter validation evidence (dev)

| Check | Result (2026-12-17 and 2026-12-18) |
|-------|------------------------------------|
| Terraform | 20 resources added, 0 changed, 0 destroyed; role trust, 4 policies, instance profile, queue and 4 rules verified in AWS |
| Install | Controller 1/1 with 0 restarts; 4 CRDs; `EC2NodeClass` and `NodePool` `Ready`; 0 errors and 0 AccessDenied in the controller log |
| Scale-up | One 2500Mi pod; NodeClaim created, launched, registered and initialized within 33 seconds of the first log line; pod running after about 150 seconds on an On-Demand `t4g.medium` |
| Scale-down | `disrupting node(s)` (`Empty`) 45 seconds after the workload was removed; node and NodeClaim deleted; instance terminated about 91 seconds after scale-down |
| Cleanup | 0 NodeClaims, 3 managed instances, no leftover volumes or interfaces; 39 application pods unchanged |

**Not verified:** a live `stop-env.sh` and `start-env.sh` run (tested only with stubbed `aws` and `kubectl`), and delivery of interruption events from the queue to the controller. Details are under Limitations in the ADR.

**Lesson:** the first test node ran for about 12 hours because the operator's public IP changed and the API became unreachable. Check the CIDR allow-list before leaving a test running.

### Karpenter Spot capacity (PETPLAT-74)

Dev only. A second NodePool, `spot`, prefers Spot instances (weight 100) and falls back to On-Demand; the On-Demand pool `default` from PETPLAT-73 is unchanged. Limits 4 vCPU and 8Gi. Spot uses its own vCPU quota. Design, cost and open items: [ADR-0019](adr/0019-karpenter-spot-nodepool.md). The interruption queue and EventBridge rules are the PETPLAT-73 ones.

**Status:** the manifests, scripts and Terraform change are in the repo and tested locally. **Spot provisioning and interruption handling are not verified live yet**; the evidence table below says what has been run.

### Procedure: Enable the Karpenter Spot NodePool (PETPLAT-74)

**When:** once, after the PETPLAT-73 install, to allow Spot nodes.
**Who:** infrastructure administrator with the `petclinic-bootstrap` profile and cluster access.
**Time:** 10 minutes.

**Steps:**
1. Create the EC2 Spot service-linked role with Terraform: save a plan, check that it adds only `module.karpenter.aws_iam_service_linked_role.spot[0]`, then apply that file:
   ```bash
   PLAN_FILE="plan-$(date -u +%Y%m%dT%H%M%SZ).out"
   terraform -chdir=terraform/environments/dev plan -input=false -out="$PLAN_FILE"
   : "${PLAN_FILE:?run the plan step first in this shell}"
   terraform -chdir=terraform/environments/dev apply "$PLAN_FILE"
   ```
   Run the plan, review it, and only then run the last two lines. The apply fails if the role already exists: then set `create_spot_service_linked_role = false` in `terraform/environments/dev/main.tf`.
2. Apply the NodePool (the script checks that the role and the node class exist):
   ```bash
   scripts/install-karpenter.sh --spot
   ```

**Verify:**
```bash
aws iam get-role --role-name AWSServiceRoleForEC2Spot --query Role.Arn --output text
kubectl get nodepool
```
- The role exists, and `default` and `spot` are both `Ready` with 0 nodes.

**Rollback:**
- Delete only the Spot NodePool. Karpenter drains and terminates its nodes, and the On-Demand NodePool `default`, the node class and the managed node group are not touched:
  ```bash
  kubectl delete nodepool spot --wait=true --timeout=10m
  ```
  Do not use the "remove all NodePools" command from the other procedure here: it also deletes `default`. This command does not touch the Spot service-linked role. Terraform owns that role, and a teardown of the dev environment would plan to delete it (see ADR-0019, Consequences).

### Procedure: Test Spot scale-up (PETPLAT-74)

**When:** after enabling the Spot NodePool.
**Who:** infrastructure administrator.
**Time:** 10 minutes. One Spot `t4g.medium` (about $0.02 per hour).

**Steps:**
1. Run the steps of [Test Karpenter scaling](#procedure-test-karpenter-scaling). With the Spot pool in place, the test pod lands on a Spot node first. To test the On-Demand pool instead, add `nodeSelector: {karpenter.sh/nodepool: default}` to the pod.

**Verify:**
```bash
kubectl get nodeclaims -o custom-columns=NAME:.metadata.name,POOL:.metadata.labels.karpenter\.sh/nodepool,CAPACITY:.metadata.labels.karpenter\.sh/capacity-type,NODE:.status.nodeName
aws ec2 describe-instances --region eu-central-1 --filters "Name=tag:karpenter.sh/nodepool,Values=spot" "Name=instance-state-name,Values=pending,running" --query 'Reservations[].Instances[].[InstanceId,InstanceType,InstanceLifecycle]' --output text
```
- The NodeClaim shows pool `spot` and capacity `spot`, and EC2 reports `spot` as the instance lifecycle. If capacity shows `on-demand`, Spot was unavailable and the fallback was used: record that, not a pass.

**Rollback:**
- Delete the test workload as in the scaling test. Never terminate the instance directly.

### Procedure: Test Spot interruption handling (simulated)

**When:** after the Spot scale-up test, with the test pod still running on the Spot node.
**Who:** infrastructure administrator with permission to send to the interruption queue.
**Time:** 10 minutes. This is a **simulation**: it tests Karpenter's handling, not the EventBridge rule or a real AWS interruption.

**Steps:**
1. Find the Spot instance and show the message without sending it:
   ```bash
   INSTANCE_ID=$(aws ec2 describe-instances --region eu-central-1 --filters "Name=tag:karpenter.sh/nodepool,Values=spot" "Name=instance-state-name,Values=running" --query 'Reservations[0].Instances[0].InstanceId' --output text)
   scripts/simulate-spot-interruption.sh "$INSTANCE_ID"
   ```
2. Send it, and watch the controller:
   ```bash
   scripts/simulate-spot-interruption.sh "$INSTANCE_ID" --send
   kubectl -n kube-system logs deployment/karpenter --since=5m | grep -iE 'interruption|nodeclaim|disrupt'
   ```
3. Remove the test workload when you have the evidence, as in the scaling test.

**Verify:**
- The log shows the interruption message was received for that node, then the NodeClaim deleted. The node was cordoned and drained, and the test pod went to a replacement node (`kubectl get pods -n karpenter-test -o wide`).
- `aws ec2 describe-instances` shows the old instance terminating (by Karpenter), and `kubectl get nodeclaims` ends with no NodeClaims after cleanup.
- If `send-message` is denied, stop: the operator needs `sqs:SendMessage` on `petclinic-dev-karpenter`.

**Rollback:**
- Delete the test namespace and the Spot NodePool. Do not terminate instances directly.

**Real interruption:** a real warning (for example AWS Fault Injection Service with `aws:ec2:send-spot-instance-interruptions`) also exercises the EventBridge rule, but needs an FIS role and experiment template that this repo does not create.

### Karpenter Spot evidence (dev)

| Check | Result |
|-------|--------|
| Terraform: format, validate, 10 module tests | Passed locally, 2026-12-18 |
| Terraform plan | 1 to add (the Spot service-linked role), 0 to change, 0 to destroy; **not applied** |
| NodePool `spot`: dry runs and configuration checks | Passed locally; **not applied** |
| EventBridge `spot-interruption` rule against a sample event | Matches (read-only API check); a rebalance event does not match |
| Scripts against stubbed `aws` and `kubectl` | Passed (start and stop keep working; simulation script refuses non-Spot and non-Karpenter instances) |
| Live Spot scale-up | **Not run** |
| Simulated interruption | **Not run** |
| Real interruption | **Not run** |

## Not covered yet

These procedures are not documented yet and are added by later stories:
- Node AMI patching and the node group part of Kubernetes version upgrades (see ADR-0013).
- Application deploy, scale and restart.
