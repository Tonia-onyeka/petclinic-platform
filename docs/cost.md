# Cost Breakdown

**Last Updated:** 2026-12-18
**Purpose:** Estimated monthly cost of the Petclinic stack on AWS (dev measured, prod as designed), what keeps billing when the environment is stopped, and ways to reduce it (PETPLAT-76).

**Related:** [Scaling and Cost (spec)](technical-spec.md#scaling-and-cost), [AWS Budget alerts (runbook)](runbook.md#aws-budget-alerts-petplat-75), [Karpenter (runbook)](runbook.md#karpenter-node-autoscaling-petplat-73), [ADR-0014](adr/0014-eks-endpoint-access-and-encryption-posture.md), [ADR-0016](adr/0016-dns-delegation-and-alb-record.md), [ADR-0018](adr/0018-karpenter-installation-and-iam.md), [ADR-0019](adr/0019-karpenter-spot-nodepool.md)

## Table of Contents

1. [Summary](#summary)
2. [Method and sources](#method-and-sources)
3. [Verified prices](#verified-prices)
4. [Actual usage cost, December 2026](#actual-usage-cost-december-2026)
5. [Dev configuration that drives cost](#dev-configuration-that-drives-cost)
6. [Operating scenarios (dev)](#operating-scenarios-dev)
7. [Karpenter and Spot capacity](#karpenter-and-spot-capacity)
8. [Dev compared with prod](#dev-compared-with-prod)
9. [Cost optimization recommendations](#cost-optimization-recommendations)
10. [Unverified items and limits of this estimate](#unverified-items-and-limits-of-this-estimate)
11. [How to refresh the figures](#how-to-refresh-the-figures)

## Summary

| Scenario (dev, per month, list prices, before credits) | Cost |
|--------------------------------------------------------|------|
| Running 24/7 (730 h) | about **$242** |
| Running 40 h/week (173 h), stopped with `scripts/stop-env.sh` the rest of the time | about **$136** |
| Stopped all month with `scripts/stop-env.sh` | about **$106** |
| Torn down between 40 h/week sessions (Terraform), for comparison | about **$56** |

- The **EKS control plane ($73), the ALB ($19.71) and the ALB's two public IPv4 addresses ($7.30) keep billing when the environment is stopped**: about $100 a month before storage. The stop script does not remove them.
- The estimate in the spec ("about $80 a month", two `t4g.small` nodes at $0) **no longer matches the stack**: dev runs 3 `t4g.medium` On-Demand nodes, which have no free tier. See [Unverified items](#unverified-items-and-limits-of-this-estimate) for the spec follow-up.
- Dev and prod are shown side by side in [Dev compared with prod](#dev-compared-with-prod). **Prod is not deployed**, so its figures are a design estimate.
- Actual December usage (1 to 18 December) was **$94.52 gross**. AWS credits covered all of it, so the net charge was $0.00. Credits hide the real run rate, so this document uses gross usage and list prices.

## Method and sources

- **Region and currency:** eu-central-1 (EU Frankfurt), USD, list prices without discounts or credits.
- **Prices:** AWS Pricing API, read-only, retrieved 2026-12-18. Where a price could not be verified it is marked *unverified* and left out of the totals.
- **Actual usage:** AWS Cost Explorer, 1 to 18 December 2026 (end date exclusive, data can lag by up to a day), filtered on `RECORD_TYPE = Usage` for gross usage.
- **Configuration:** Terraform in `terraform/environments/{dev,prod}` and read-only checks of the running dev environment on 2026-12-18.
- **Hours:** a month is 730 hours. "40 h/week" is 173 hours a month.
- Figures are rounded to cents in the tables and to whole dollars in the summary. They are estimates, not an invoice.

## Verified prices

| Item | Price | Unit | Pricing API usage type |
|------|-------|------|------------------------|
| EKS control plane | $0.10 | per cluster-hour | `EUC1-AmazonEKS-Hours:perCluster` |
| EC2 `t4g.medium` On-Demand | $0.0384 | per hour | `EUC1-BoxUsage:t4g.medium` |
| EC2 `t4g.small` On-Demand | $0.0192 | per hour | `EUC1-BoxUsage:t4g.small` |
| RDS `db.t4g.micro` MySQL, single-AZ | $0.019 | per hour | `EUC1-InstanceUsage:db.t4g.micro` |
| RDS gp2 storage | $0.137 | per GB-month | `EUC1-RDS:GP2-Storage` |
| RDS backup storage beyond the allocated size | $0.103 | per GB-month | `EUC1-RDS:ChargedBackupUsage` |
| EBS gp3 | $0.0952 | per GB-month | `EUC1-EBS:VolumeUsage.gp3` |
| EBS gp2 | $0.119 | per GB-month | `EUC1-EBS:VolumeUsage.gp2` |
| Application Load Balancer | $0.027 | per hour | `EUC1-LoadBalancerUsage` |
| ALB capacity unit | $0.008 | per LCU-hour | `EUC1-LCUUsage` |
| Public IPv4 address (in use or idle) | $0.005 | per hour | `EUC1-PublicIPv4:InUseAddress` |
| CloudWatch vended logs (EKS control-plane logs) | $0.63 | per GB ingested, first 10 TB | `EUC1-VendedLog-Bytes` |
| CloudWatch Logs storage | $0.0324 | per GB-month | `EUC1-TimedStorage-ByteHrs` |
| ECR storage | $0.10 | per GB-month | `EUC1-TimedStorage-ByteHrs` |
| S3 Standard | $0.0245 | per GB-month, first 50 TB | `EUC1-TimedStorage-ByteHrs` |
| DynamoDB on-demand read | $0.1525 | per million read units | `EUC1-ReadRequestUnits` |
| DynamoDB storage | $0 / $0.306 | per GB-month, first 25 GB free / beyond | `EUC1-TimedStorage-ByteHrs` |
| KMS customer-managed key | $1.00 | per key-month | `eu-central-1-KMS-Keys` |
| Route 53 hosted zone | $0.50 | per zone-month (first 25) | `HostedZone` |
| Secrets Manager | $0.40 / $0.05 | per secret-month / per 10,000 API calls | `EUC1-AWSSecretsManager-Secrets` |
| SQS standard queue | $0.40 | per million requests | `EUC1-Requests-Tier1` |
| Data transfer out to the internet | $0.09 | per GB, first 10 TB (beyond the free allowance) | `EUC1-DataTransfer-Out-Bytes` |

**Free allowances seen in the bill:** the first 5 GB of log ingestion each month and the first 500 MB of ECR storage (see below). The December `t4g.small` charge is consistent with a Graviton trial allowance of 750 `t4g.small` hours a month (inferred from the bill, not confirmed). It covers `t4g.small` only, so it does not apply to the `t4g.medium` nodes now in use.

**Not a list price:** Spot prices vary by hour. See [Karpenter and Spot capacity](#karpenter-and-spot-capacity).

## Actual usage cost, December 2026

Cost Explorer, 1 to 18 December 2026, split by charge type:

| Charge type | Amount |
|-------------|--------|
| Gross usage (`Usage`) | $94.52 |
| Credits | -$94.52 |
| Tax | $0.00 |
| **Net** | **$0.00** |

Gross usage by service and main usage type:

| Service / usage type | Quantity | Gross cost |
|----------------------|----------|------------|
| EKS control plane (`AmazonEKS-Hours:perCluster`) | 403 h | $40.30 |
| CloudWatch control-plane logs (`VendedLog-Bytes`) | 20.88 GB | $10.00 |
| EC2 `t4g.small` (`BoxUsage`) | 1,070 h | $6.15 |
| EC2 `t4g.medium` (`BoxUsage`) | 135 h | $5.18 |
| Load balancer (`LoadBalancerUsage`) | 362 h | $9.77 |
| Public IPv4 (`InUseAddress`) | 1,934 h | $9.67 |
| RDS instance (`db.t4g.micro`) | 402 h | $7.64 |
| EBS gp3 | 33.6 GB-month | $3.20 |
| RDS gp2 storage | 10.81 GB-month | $1.48 |
| Route 53, Secrets Manager, ECR, regional transfer, CPU credits, Cost Explorer | | about $1.10 |

Reading the figures:
- Prices match the list prices above. The CloudWatch charge equals (20.88 GB - 5 GB free) x $0.63, and the `t4g.small` charge equals (1,070 h - 750 h) x $0.0192, which suggests a 750-hour Graviton allowance.
- Dev ran `t4g.small` nodes until mid-December, then `t4g.medium` (135 hours so far). The December total therefore understates what a full month of the current stack costs.
- **Control-plane logs are the third-largest line**, after the control plane and the load balancer. They are also the only large item that scales with API activity.
- **Credits:** Cost Explorer does not show the remaining credit balance. Check it in the Billing console. ADR-0016 recorded about $38 of credits on 2026-11-26; December alone used $94.52, so do not rely on that figure.
- **Budget:** the account's `petclinic-new-account-monthly-budget` is $5 and excludes credits and refunds, so it measures gross usage. AWS Budgets reports $94.52 of actual spend against that $5 limit, well past the 50%, 80% and 100% notifications. Email delivery has not been independently confirmed (PETPLAT-75).

## Dev configuration that drives cost

| Resource | Setting (Terraform and live) |
|----------|------------------------------|
| EKS | `petclinic-dev`, Kubernetes 1.36, standard support, control-plane logs `api`, `audit`, `authenticator`, 7-day retention |
| Managed nodes | 3 x `t4g.medium` On-Demand (min 2, desired 3, max 4), 20 GB gp3 root volume each |
| RDS | `db.t4g.micro` MySQL 8.0, single-AZ, 20 GB gp2 (autoscaling to 100 GB), 1-day backups, no Performance Insights or enhanced monitoring |
| Load balancer | 1 internet-facing ALB in 2 zones (created by the Ingress, not by Terraform) |
| Public IPv4 | 5: one per node and two for the ALB. No NAT gateway, by design |
| Persistent volumes | Prometheus 10 GB, Loki 10 GB, Grafana 5 GB (gp3), kept when nodes stop |
| ECR | 8 repositories, 4.57 GB of images |
| Other | 1 Route 53 zone, 1 Secrets Manager secret, S3 state bucket (about 0.2 MB), DynamoDB lock table (on-demand), SQS interruption queue, 4 EventBridge rules, 4 KMS keys (all AWS-managed, so no charge) |
| Karpenter | Controller on the managed nodes; extra nodes only while pods need them (see below) |

## Operating scenarios (dev)

Monthly, list prices, before credits. **The three scenarios use the actual dev configuration above**, not the earlier two-node assumption.

| Line item | 24/7 (730 h) | 40 h/week, `stop-env.sh` otherwise | Stopped all month |
|-----------|-------------:|-----------------------------------:|------------------:|
| EKS control plane | 73.00 | 73.00 | 73.00 |
| EC2 managed nodes (3 x `t4g.medium`) | 84.10 | 19.93 | 0.00 |
| Node root volumes (gp3) | 5.71 | 1.35 | 0.00 |
| Persistent volumes (gp3) | 2.38 | 2.38 | 2.38 |
| RDS instance | 13.87 | 3.29 | 0.00 |
| RDS storage (gp2) | 2.74 | 2.74 | 2.74 |
| ALB (hourly) | 19.71 | 19.71 | 19.71 |
| Public IPv4: ALB (2) | 7.30 | 7.30 | 7.30 |
| Public IPv4: nodes (3) | 10.95 | 2.59 | 0.00 |
| EKS control-plane logs: ingestion | 20.68 | 2.50 | 0.00 |
| EKS control-plane logs: storage | 0.29 | 0.29 | 0.00 |
| Route 53 zone | 0.50 | 0.50 | 0.50 |
| Secrets Manager (1 secret) | 0.40 | 0.40 | 0.40 |
| ECR storage | 0.41 | 0.41 | 0.41 |
| **Total** | **242.03** | **136.39** | **106.44** |

Assumptions:
- **Log volume** is 0.0518 GB per control-plane hour, taken from December (20.88 GB over 403 hours). That includes the busy first weeks. Real volume may be lower. Ingestion is charged beyond 5 GB a month.
- **ALB capacity units** were below $0.01 in December and are taken as zero.
- **Data transfer** to the internet was not observed and is taken as zero. Regional transfer was $0.08 in December.
- **Backups:** RDS backups within the allocated size are free; 1-day retention is expected to stay within that.
- **EBS:** node root volumes exist only while the nodes do; persistent volumes remain when nodes are scaled to zero.

### What keeps billing when the environment is stopped

`scripts/stop-env.sh dev` removes Karpenter NodePools (and their nodes), stops RDS and scales the managed node group to zero. It does **not** touch the following, which continue to bill:

| Still billing | Per month | Why |
|---------------|----------:|-----|
| EKS control plane | $73.00 | Cluster stays up; only Terraform teardown removes it |
| ALB (hourly) | $19.71 | Created by the Ingress; the script does not remove it (ADR-0016) |
| Public IPv4 of the ALB (2) | $7.30 | Attached to the ALB |
| Persistent volumes (25 GB) | $2.38 | Volumes outlive the nodes |
| RDS storage (20 GB) | $2.74 | A stopped instance still bills for storage |
| Route 53, Secrets Manager, ECR | about $1.31 | Always on |

Also note that **AWS restarts a stopped RDS instance after 7 days**. If nobody stops it again, it bills $0.019 an hour until it is stopped.

Node public IPs and root volumes disappear with the nodes, so they stop billing.

## Karpenter and Spot capacity

Karpenter nodes exist only while pods need them, so they are **not** in the table above. Each node (`t4g.medium`) costs:

| Capacity | Hourly (instance + public IPv4) | Source |
|----------|--------------------------------:|--------|
| On-Demand | $0.0434 ($0.0384 + $0.005) | Verified list price |
| Spot (observed 2026-12-18) | $0.0218 to $0.0260 ($0.0168 to $0.0210 + $0.005) | EC2 Spot price history, **not** a list price |

- **Limits:** the On-Demand NodePool `default` allows at most 2 vCPU (one node); the Spot-preferred NodePool `spot` allows 4 vCPU (two nodes). Worst case, if every node is on Spot: about $0.05 an hour for the pool. Spot nodes use the separate Spot vCPU quota (8), so they do not use up the On-Demand headroom.
- **Fallback:** the `spot` pool falls back to On-Demand when Spot is not available, which costs the On-Demand rate. The On-Demand quota (8 vCPU, 6 in use) allows one more node.
- **Spot status (PETPLAT-74):** the Spot NodePool is installed, but Spot provisioning and interruption handling have not been validated live yet. Treat Spot savings as expected, not proven. See [ADR-0019](adr/0019-karpenter-spot-nodepool.md).
- **Free parts:** the Spot service-linked role, the extra NodePool, the EventBridge rules and the interruption queue (SQS free allowance) cost nothing noticeable.
- **Stopping:** `stop-env.sh` deletes the NodePools before it stops anything, so Karpenter nodes do not keep billing after a stop.

## Dev compared with prod

Prod is **not deployed** (`terraform/environments/prod` is plan-only), so these are design figures at 24/7 and list prices, with dev as measured.

| Item | Dev (running) | Prod (design) |
|------|---------------|---------------|
| Nodes | 3 x `t4g.medium`, 20 GB root each | 2 x `t4g.small` (min 2, max 4), 20 GB root each |
| EKS log retention | 7 days | 30 days |
| RDS | `db.t4g.micro`, 20 GB gp2, 1-day backups | Same instance and storage; storage can grow to 100 GB; 30-day backups; deletion protection |
| Application replicas | 1 | 2 or more, with autoscaling (`helm-values/prod.yaml`) |
| Cost, 24/7 | **$242.03** | **$181.35** as designed |
| Cost, 24/7, if prod used dev-size nodes | | **$242.97** |

The prod column uses the same load balancer, log volume and persistent volumes as dev. The difference is nodes and log retention:

| Line item | Dev | Prod (design) |
|-----------|----:|--------------:|
| EKS control plane | 73.00 | 73.00 |
| EC2 nodes | 84.10 | 28.03 |
| Node root volumes | 5.71 | 3.81 |
| Persistent volumes | 2.38 | 2.38 |
| RDS instance and storage | 16.61 | 16.61 |
| ALB and its IPv4 addresses | 27.01 | 27.01 |
| Node public IPv4 | 10.95 | 7.30 |
| EKS logs (ingestion and storage) | 20.97 | 21.91 |
| Route 53, Secrets Manager, ECR | 1.31 | 1.31 |
| **Total** | **242.03** | **181.35** |

**Caveats on prod:**
- Two `t4g.small` nodes may not hold prod's replicas, because dev needed `t4g.medium` for memory. If prod needs dev-size nodes, it costs about the same as dev, plus whatever extra backup storage 30-day retention uses (not verified).
- Running **both** environments 24/7 would cost about $423 to $485 a month. Prod's 30-day backup storage and any extra secrets are not priced here.
- The prod deployment is intentionally deferred for cost (see `docs/argocd.md`).

## Cost optimization recommendations

Savings are per month, against the 24/7 or stopped figures above, at list prices.

| # | Recommendation | Saves | Trade-off |
|---|----------------|------:|-----------|
| 1 | Stop dev outside working hours (`stop-env.sh` for roughly 557 of 730 hours) | about $106 (242 to 136) | The control plane and ALB still bill |
| 2 | Delete the Ingress (and so the ALB) while stopped, and recreate it on start | about $27 (ALB $19.71 and two IPv4 $7.30) | Needs the teardown order in ADR-0016; the ALB address changes |
| 3 | Tear the environment down with Terraform between sessions instead of only stopping it | about $80 more at 40 h/week (136 to 56) | Slow restart; RDS data and volumes must be restored; the spec's original approach |
| 4 | Review control-plane logs: about $20.68 a month at December volume. Options are shorter retention (small effect), or dropping `audit` | up to about $21 | `audit` is the usual largest source and is documented as wanted in ADR-0014. This needs a decision, not a default |
| 5 | Use Spot for burst capacity through Karpenter (once validated) | about $0.02 an hour per node | Interruptions; tested only in dev |
| 6 | Run the managed node group on Spot capacity | about $38 to $47 of the $84 | Managed application nodes can be interrupted; not recommended without replicas and disruption budgets |
| 7 | Keep one public IP per node: moving nodes behind NAT adds about $35 a month per gateway plus data charges, so this is already the cheaper design | (avoids about $35+) | Nodes are public; security groups are the perimeter (see CLAUDE.md) |
| 8 | Set the budget to what you intend to spend. The $5 limit excludes credits and is already exceeded | n/a | A budget change is a separate PETPLAT-75 decision |
| 9 | Keep ECR lifecycle rules and 7-day dev log retention | small | Already in place |

Notes:
- **Not recommended:** reducing to two nodes. Node memory was 57 to 74 percent used on three nodes, so two would not hold the current pods.
- **Already optimized:** gp3 instead of gp2 for node and persistent volumes, single-AZ RDS, no NAT gateway, 1-day RDS backups and no Performance Insights.

## Unverified items and limits of this estimate

- **Credit balance:** not available from Cost Explorer. Check Billing.
- **ALB capacity units and data transfer out:** assumed zero (no measurable charge in December).
- **DynamoDB writes, KMS in prod, prod secrets, RDS backup storage:** not priced or not verified. The amounts are expected to be small. DynamoDB on-demand write units were not retrieved.
- **Log volume:** extrapolated from 18 days of December. It may be overstated because it includes installation traffic.
- **Free allowances:** the 5 GB of log ingestion and the 500 MB of ECR storage are inferred from the December bill, not from a pricing page.
- **Spot prices:** market prices that change hourly; Spot provisioning is not validated live.
- **Prod:** not deployed. Figures follow the Terraform design only.
- **Technical spec:** the "Monthly Cost Estimate" section of `docs/technical-spec.md` now contains a short summary that links to this document. Keep the two consistent when either is updated.
- **Pricing changes:** AWS changes prices. Refresh the figures when they matter.

## How to refresh the figures

Run these read-only checks with the `petclinic-bootstrap` profile in eu-central-1.

Gross usage and credits for the month (Cost Explorer; each request costs $0.01):
```bash
aws ce get-cost-and-usage --time-period Start=$(date -u +%Y-%m-01),End=$(date -u -d '+1 day' +%Y-%m-%d) --granularity MONTHLY --metrics UnblendedCost --group-by Type=DIMENSION,Key=RECORD_TYPE --region us-east-1
aws ce get-cost-and-usage --time-period Start=$(date -u +%Y-%m-01),End=$(date -u -d '+1 day' +%Y-%m-%d) --granularity MONTHLY --metrics UnblendedCost UsageQuantity --group-by Type=DIMENSION,Key=USAGE_TYPE --filter '{"Dimensions":{"Key":"RECORD_TYPE","Values":["Usage"]}}' --region us-east-1
```

A list price, for example the EKS control plane (use one `--filters` flag with several values; repeating the flag keeps only the last filter):
```bash
aws pricing get-products --region us-east-1 --service-code AmazonEKS --filters "Type=TERM_MATCH,Field=location,Value=EU (Frankfurt)" "Type=TERM_MATCH,Field=usagetype,Value=EUC1-AmazonEKS-Hours:perCluster"
```

Budget actual against its limit:
```bash
aws budgets describe-budget --account-id "$(aws sts get-caller-identity --query Account --output text)" --budget-name petclinic-new-account-monthly-budget --query 'Budget.[BudgetLimit.Amount,CalculatedSpend.ActualSpend.Amount]' --output text
```

Current Spot prices for the instance types in use:
```bash
aws ec2 describe-spot-price-history --region eu-central-1 --instance-types t4g.small t4g.medium --product-descriptions "Linux/UNIX" --start-time "$(date -u -d '-3 hours' +%Y-%m-%dT%H:%M:%SZ)" --query 'SpotPriceHistory[].[InstanceType,AvailabilityZone,SpotPrice]' --output text
```
