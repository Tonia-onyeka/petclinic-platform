# Secrets Management

**Last Updated:** 2026-11-27
**Purpose:** How secrets reach the petclinic services, how to install External Secrets Operator (ESO) and how to add or rotate a secret (PETPLAT-33 to PETPLAT-37).

**Status (2026-11-26): the code exists. Nothing here has been applied or verified on a cluster.** Design and risks: [ADR-0017](adr/0017-secrets-management-external-secrets.md).

## Table of Contents

1. [Secrets](#secrets)
2. [Deployment order](#deployment-order)
3. [Write or rotate the OpenAI API key](#write-or-rotate-the-openai-api-key)
4. [Add a new secret](#add-a-new-secret)
5. [Verify](#verify)

## Secrets

| AWS secret | Created by | Kubernetes Secret (keys) |
|---|---|---|
| `petclinic/{env}/rds-credentials` | `terraform/modules/rds/` | `rds-credentials` (`username`, `password`) |
| `petclinic/{env}/openai-api-key` | `terraform/modules/secrets/` | `openai-api-key` (`OPENAI_API_KEY`) |
| `petclinic/{env}/config-server/git-username`, `git-password` (optional) | `terraform/modules/secrets/` | None yet |

## Deployment order

Dev only; Prod needs separate approval. Each step changes AWS or the cluster.

1. Terraform: apply the dev environment (`secrets` and `eso` modules) with a saved plan, as in the [runbook](runbook.md#dns-and-ingress-e-6). New modules need `terraform init` first.
2. Add the cluster to the kubeconfig. `update-kubeconfig` **switches the current context**, so the second part restores the previous one (it prints an error if there was none; ignore it):
   ```bash
   PREVIOUS="$(kubectl config current-context || true)"
   aws eks update-kubeconfig --name petclinic-dev --region eu-central-1 --profile petclinic-bootstrap
   kubectl config use-context "$PREVIOUS"
   CTX=arn:aws:eks:eu-central-1:<ACCOUNT_ID>:cluster/petclinic-dev
   ```
3. Check that at least three pod slots are free: compare the sum of `MAXPODS` with the number of running and pending pods.
   ```bash
   kubectl --context "$CTX" get nodes -o custom-columns=NAME:.metadata.name,MAXPODS:.status.allocatable.pods
   kubectl --context "$CTX" get pods -A --field-selector=status.phase!=Succeeded,status.phase!=Failed --no-headers | wc -l
   ```
4. Install ESO. The script passes the context explicitly and does not switch it. It applies with `--force-conflicts`, so a re-run takes back any field of the ESO objects that another tool or a manual edit changed.
   ```bash
   bash scripts/install-eso.sh --env dev
   kubectl --context "$CTX" -n external-secrets get pods
   ```
5. Create the namespace `petclinic-dev` (PETPLAT-38, Epic E-8).
6. Apply the store and the ExternalSecrets, only when all ESO pods are ready:
   ```bash
   kubectl --context "$CTX" apply -k k8s/overlays/dev/external-secrets
   ```

**Admission webhook:** ESO validates every `ExternalSecret`, `SecretStore` and `ClusterSecretStore` in the whole cluster with `failurePolicy: Fail` (5 second timeout). While the `external-secrets-webhook` pod is not ready (for example `Pending` for lack of pod slots, or restarting), creating, updating **and deleting** those objects is rejected. Existing Kubernetes Secrets stay. To recover, check the pod and its events:

```bash
kubectl --context "$CTX" -n external-secrets get pods
kubectl --context "$CTX" -n external-secrets describe deployment external-secrets-webhook
```

To inspect the operator manifest without a cluster: `bash scripts/install-eso.sh --render-only <file>`.

## Write or rotate the OpenAI API key

Never put the key in a tfvars file, a command argument or a log. Do not set `TF_LOG`.

1. In `terraform/environments/{env}/terraform.tfvars`, set `openai_api_key_version` to the next number (first time: `1`).
2. In one bash shell, read the key without echo, then plan and apply:
   ```bash
   read -rs -p "OpenAI API key: " TF_VAR_openai_api_key && export TF_VAR_openai_api_key && echo
   PLAN_FILE="plan-$(date -u +%Y%m%dT%H%M%SZ).out"
   terraform -chdir=terraform/environments/{env} plan -input=false -out="$PLAN_FILE"
   ```
   Review the plan, then:
   ```bash
   : "${PLAN_FILE:?run the plan step first in this shell}"
   terraform -chdir=terraform/environments/{env} apply "$PLAN_FILE"
   unset TF_VAR_openai_api_key
   ```
3. Keep in mind: while the version is above `0`, every later plan and apply of that environment needs the variable exported again.
4. ESO picks up the new value within one hour. Force it with:
   ```bash
   kubectl --context "$CTX" -n petclinic-{env} annotate externalsecret openai-api-key force-sync="$(date +%s)" --overwrite
   ```
5. Pods do not reread environment variables. Once `genai-service` is deployed (E-8), restart it, using its actual Deployment name:
   ```bash
   kubectl --context "$CTX" -n petclinic-{env} rollout restart deployment/genai-service
   ```

## Add a new secret

1. Add `aws_secretsmanager_secret` (and, if Terraform writes the value, a `secret_string_wo` version with its own version number) to `terraform/modules/secrets/`, named `petclinic/{env}/<name>`. Value variables must be `sensitive = true` and `ephemeral = true`.
2. Add the ARN to the module output `secret_arns`. The `eso` module then grants read access to it; without this ESO gets `AccessDenied`.
3. Add `k8s/base/external-secrets/<name>.yaml` (namespace `petclinic-ENV`, key `petclinic/ENV/<name>`), list it in that directory's `kustomization.yaml`, and add the namespace and key replacements to both overlays.
4. Render and check: `kubectl kustomize k8s/overlays/{env}/external-secrets` must contain no `ENV`.
5. Apply Terraform first, then the overlay. Update the table above.

## Verify

Never print secret values. These show status and key names only.

`CTX` is the context of the `{env}` cluster ([Deployment order](#deployment-order), step 2).

```bash
kubectl --context "$CTX" get clustersecretstore aws-secrets-manager
kubectl --context "$CTX" -n petclinic-{env} get externalsecret
kubectl --context "$CTX" -n petclinic-{env} describe secret rds-credentials
```

- The store is `Valid`, each ExternalSecret is `SecretSynced`, and `describe` lists the keys `username` and `password` with byte counts.
- `openai-api-key` stays in error until a key has been written.
- PETPLAT-34 asks for a test ExternalSecret: `rds-credentials` serves as that test.
