# ADR-0016: Dev subdomain delegation, load balancer controller and ALB alias record

**Last Updated:** 2026-11-26
**Purpose:** Records how the dev hostname is delegated to Route 53, how the certificate and the AWS Load Balancer Controller are set up, and how the DNS record is connected to an ALB that Terraform does not create (E-6).

**Status:** Proposed
**Date:** 2026-11-26
**Related:** [ADR-0012](0012-alb-ip-target-type-and-sg-ownership.md), [DNS and Ingress (spec)](../technical-spec.md#dns-and-ingress), [runbook](../runbook.md#dns-and-ingress-e-6), PETPLAT-28 to PETPLAT-32
**Backlog note:** `docs/jira-backlog.md` and `docs/technical-spec.md` are unchanged. The differences from them are listed under [Deviations](#deviations).

## Table of Contents

1. [Context](#context)
2. [Decision](#decision)
3. [DomainKing NS records](#domainking-ns-records)
4. [Order of operations](#order-of-operations)
5. [Deviations](#deviations)
6. [Consequences](#consequences)
7. [Cost](#cost)
8. [Teardown order](#teardown-order)
9. [Deferred to E-8](#deferred-to-e-8)

## Context

`tonettech.name.ng` is registered with DomainKing and already serves web and mail records. When inspected on 2026-11-26 its name servers were `dan1.host-ww.net` and `dan2.host-ww.net`. Moving the whole domain to Route 53 risks an outage of those records. The spec assumes a zone for the whole domain and a wildcard certificate. The Dev EKS nodes use an IMDS hop limit of 1 and allow few pods (t4g.small).

## Decision

1. **Delegate only the Dev subdomain.** Terraform creates a Route 53 zone for `petclinic-dev.tonettech.name.ng`. The parent domain and its name servers stay as they are. No zone is created for the parent domain.
2. **Certificate for the exact hostname**, DNS-validated, in `eu-central-1`.
3. **Two-stage validation.** `wait_for_certificate_validation` is `false` at first, because validation cannot succeed before delegation. It is set to `true` after the NS records resolve.
4. **Separate `lb-controller` module** for the controller's IAM policy and IRSA role, so the `eks` module is not changed.
5. **Controller v3.6.3 with a reduced IAM policy.** The policy is the official v3.6.3 policy with write permissions removed and nothing added (see [Reduced IAM policy](#reduced-iam-policy)). Version 3.7.0 was released two days before this decision and changes both CRDs and IAM, so 3.6.3 was chosen. The controller's documentation states a Kubernetes 1.22+ requirement; operation on 1.36 is unverified until installed. As ADR-0012 requires, the Ingress annotations were checked against the v3.6.3 documentation on 2026-11-26, including security groups referenced by `Name` tag and no backend rules by default with a custom security group. `load-balancer-name` takes effect only when the Ingress is created.
6. **Explicit region and VPC ID** for the controller; the IMDS hop limit stays 1. One replica in Dev, replaced in place during upgrades. The Service mutating webhook is disabled because every Service is ClusterIP.
7. **Certificate discovery by host.** The Ingress has no `certificate-arn` annotation. The controller picks the issued ACM certificate that matches the rule host, so no ARN is committed or goes stale. Any other issued certificate in the account that matches this host would also be attached.
8. **Alias record read by ALB name.** The Ingress names the ALB `petclinic-dev-alb`. With `create_alb_record = true`, Terraform reads it with `data "aws_lb"` and creates an A alias. With `false` (default), neither exists in the plan. Terraform does not manage the ALB, so there is no dependency cycle. ExternalDNS was not chosen: it is not in the spec and uses pod capacity.

### Reduced IAM policy

`terraform/modules/lb-controller/iam_policy.json` is the official v3.6.3 policy minus the actions below. The unmodified original is kept beside it as `iam_policy.upstream-v3.6.3.json`, and `tests/policy.tftest.hcl` fails if anything other than these removals differs.

| Removed | Why it is not needed here |
|---|---|
| `ec2:AuthorizeSecurityGroupIngress`, `RevokeSecurityGroupIngress`, `CreateSecurityGroup`, `DeleteSecurityGroup`, `CreateTags`, `DeleteTags` (unconditional, or limited only by the presence of the cluster tag) | Terraform owns the security groups (ADR-0012). With a `security-groups` annotation and no backend rules, the controller issues no security group writes. This removes the ability to open any security group, including the RDS one |
| `wafv2` and `waf-regional` `AssociateWebACL` and `DisassociateWebACL`, `elasticloadbalancing:SetWebAcl`, `shield:CreateProtection` and `DeleteProtection` | No WAF or Shield protection is used, and all three integrations are disabled in the Helm values |

The behaviour was checked by reading the v3.6.3 controller source on 2026-11-26. **It has not been run**; the [smoke test](#deferred-to-e-8) and the controller logs are the first proof.

**Conditions that must hold** (otherwise the controller reports `AccessDenied` and the load balancer is not reconciled):

- Every Ingress sets `alb.ingress.kubernetes.io/security-groups`, leaves `manage-backend-security-group-rules` at `"false"` and requests no WAF or Shield.
- The Helm values keep `enableBackendSecurityGroup`, `enableShield`, `enableWaf` and `enableWafv2` at `false`.
- No Service of type `LoadBalancer` is used; for it the controller normally manages a security group.

### Remaining broad permissions

The policy has no `*` or `service:*` actions, but several statements still use `Resource: "*"` or account-wide ARN patterns. This is a proposed exception to the least-privilege rule; it needs approval together with this ADR. Where a statement is limited by the `elbv2.k8s.aws/cluster` tag, the condition checks that the tag key is present or absent, not that its value is `petclinic-dev`, so the role can also act on resources tagged for another cluster in the account. Restricting by tag value and region is deferred until the unrestricted load balancer actions have been proven to work.

| Permissions | Scope in the policy |
|---|---|
| EC2 and ELB `Describe*`, other EC2 reads | `*`; most do not support resource-level permissions |
| ACM, IAM server certificate, Cognito, WAF and Shield reads | `*` |
| `iam:CreateServiceLinkedRole` | `*`, limited to the ELB service |
| Load balancer and target group create, modify and delete | `*`, limited by the presence of the cluster tag |
| Listener and rule create, modify and delete; listener certificates; rule priorities | `*`, no condition: every load balancer in the account |
| `RegisterTargets`, `DeregisterTargets` | Any target group, no condition |
| `AddTags`, `RemoveTags` on listeners and rules | Any listener or rule, no condition |

## DomainKing NS records

Done by the domain owner, after the first apply. Add the records wherever DNS for the parent domain is edited (the authoritative servers above; whether that is DomainKing's DNS panel or a hosting panel, and whether it allows NS records for a subdomain, is **unverified**).

1. Get the four name servers: `terraform -chdir=terraform/environments/dev output dns_zone_name_servers`.
2. In the DNS zone of `tonettech.name.ng`, add **four NS records** with host `petclinic-dev` (some panels want the full name `petclinic-dev.tonettech.name.ng.`), one per name server.
3. Do **not** change the domain's own name servers, and do not edit any other record. There must be no A or CNAME record for `petclinic-dev` at the parent.
4. Verify: `nslookup -type=NS petclinic-dev.tonettech.name.ng 8.8.8.8` lists the four Route 53 servers. Resolvers may cache the earlier "does not exist" answer; the parent zone's default TTL was 86400 seconds, so allow up to a day.

## Order of operations

| Stage | Action | Flags |
|---|---|---|
| 1 | Apply: zone, certificate request, validation record, IAM policy and role | both `false` |
| 2 | Add NS records; then apply to wait for the certificate | `wait_for_certificate_validation = true` |
| 3 | Install the controller | |
| 4 | After E-8 provides `petclinic-dev` and `api-gateway`: apply the Ingress and wait for the ALB to be `active` | |
| 5 | Apply the alias record | `create_alb_record = true` |

Commands: [runbook](../runbook.md#dns-and-ingress-e-6).

## Deviations

| Source | Says | Implemented | Reason |
|---|---|---|---|
| Spec, ACM | Wildcard `*.{domain}` | `petclinic-dev.tonettech.name.ng` | Only the subdomain is delegated |
| Spec, Route 53 | Zone `{domain}` | Zone for the Dev subdomain | Parent records stay untouched |
| Spec, `dns` outputs | `name_servers` | `zone_name_servers` | PETPLAT-28 name |
| Spec, `dns` inputs | `domain_name`, `tags` | Also `project`, `environment`, `wait_for_validation` | Mandatory tags as in other modules; two-stage validation |
| Spec annotations and PETPLAT-30 | `certificate-arn` annotation | Discovery by host | No committed or stale ARN |
| Spec annotations | `kubernetes.io/ingress.class` | `spec.ingressClassName` only | The annotation is deprecated |
| Spec, IRSA Roles | "AWS Load Balancer Controller IAM policy (managed)" | Customer-managed policy: upstream minus security group, WAF and Shield writes | Least privilege; protects the Terraform security groups |
| Not in spec | | `load-balancer-name`, `ssl-policy` (TLS 1.2 and 1.3), `tags` annotations | Alias lookup, no old TLS versions, resource tags |
| Required tags | `ManagedBy=terraform` | `ManagedBy=aws-load-balancer-controller` on the ALB and target groups | Terraform does not manage them |
| CLAUDE.md labels | `managed-by=Helm` | `managed-by=kubectl` on the Ingress | `.claude/rules/kubernetes.md`; it is not a Helm resource |

Prod is not changed. `petclinic.tonettech.name.ng` needs its own delegation (or a parent-zone migration) in a later decision.

## Consequences

**Positive**
- Existing web and mail records are not touched.
- No ALB, certificate or zone identifiers are hardcoded.

**Negative / obligations**
- Recreating the zone gives new name servers, so the NS records must be replaced.
- If the ALB is recreated, Terraform must be applied again to update the alias.
- With `create_alb_record = true` and no ALB, every Dev plan fails.
- Controller features that write security groups, WAF or Shield do not work without a policy change.
- On every controller upgrade, the removals must be re-applied to the new upstream policy and re-checked against the controller source.
- While the single controller replica restarts, Ingress changes and new pod IPs are not registered.
- The ALB name, security group name and hostname are repeated in the Ingress and Terraform; change them together.

## Cost

Approximate list prices, **not verified** against the AWS pricing API; check Billing before deploying.

| Resource | Approximate cost |
|---|---|
| Route 53 hosted zone | USD 0.50 per month, plus queries; alias queries to an ALB are free |
| ACM public certificate (non-exportable) | Free |
| IAM role and policy | Free |
| ALB | About USD 20 per month, plus usage (LCU) charges |
| Public IPv4 addresses of the ALB (two zones) | About USD 7 per month |

On 2026-11-26 the account was on the AWS Free plan with about USD 38 of credits. Do not assume a 12-month free ALB tier applies. `scripts/stop-env.sh` does not remove the ALB.

## Teardown order

Follow this order; an ALB left behind keeps billing and blocks deletion of the subnets, security group and VPC.

1. Set `create_alb_record = false` and apply (removes the alias).
2. Delete the Ingress **while the controller is still running**.
3. Wait until the ALB and its target groups are gone.
4. Uninstall the controller: `helm uninstall aws-load-balancer-controller -n kube-system`.
5. Remove the `petclinic-dev` NS records at the parent domain **before** deleting the zone (a dangling delegation can be taken over).
6. Destroy the Terraform resources, manually and with approval.

## Deferred to E-8

The controller itself can be verified before E-8 with the temporary, HTTP-only `k8s/platform/aws-load-balancer-controller/test/alb-smoke-test.yaml` (PETPLAT-29). It creates a billed public ALB, needs approval, and is deleted in the same session; its header has the commands, pass criteria and cleanup order. It does not exercise HTTPS or certificate permissions.

The namespace `petclinic-dev` (PETPLAT-38) and the `api-gateway` Service (PETPLAT-43) do not exist yet and are not created by E-6. Until they do, the controller cannot build the load balancer for this Ingress. These criteria are therefore **not verified**:

- PETPLAT-30: ALB created and accessible.
- PETPLAT-31: application reachable over HTTPS; HTTP redirects to HTTPS.
- ADR-0012: target group reports healthy targets on port 8080.
