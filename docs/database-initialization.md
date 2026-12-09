# Database Initialization

**Last Updated:** 2026-11-25
**Purpose:** How the shared `petclinic` MySQL database on RDS gets its schemas and seed data, which SQL scripts are used and in what order, and how the services connect to it. Covers PETPLAT-24.

**Status (2026-11-25):** The strategy and connection settings below are documented from the application repository and the upstream configuration repository. The dev RDS database is **initialized**: the three schema scripts were executed once, manually and in order, and all seven tables exist with zero rows (see [Verification status](#verification-status)). Database connectivity and authentication were verified from a temporary test pod using the RDS master credentials, **not from an application service**. **Application-service connectivity is unverified.** It can only be checked after the services are deployed to the cluster, which PETPLAT-48 does; PETPLAT-48 does not list this check among its acceptance criteria, so it must be carried out explicitly during that deployment.

**Related:** [RDS Database (spec)](technical-spec.md#rds-database), [Secrets Management (spec)](technical-spec.md#secrets-management), [Init Containers (spec)](technical-spec.md#init-containers-startup-order-enforcement), Terraform module `terraform/modules/rds/`, [Runbook](runbook.md)

## Table of Contents

1. [Strategy](#strategy)
2. [Database and schema scripts](#database-and-schema-scripts)
3. [Initialization order](#initialization-order)
4. [Datasource configuration](#datasource-configuration)
5. [Kubernetes implementation (not done yet)](#kubernetes-implementation-not-done-yet)
6. [Verification status](#verification-status)
7. [Procedure: Check the tables after the services have started](#procedure-check-the-tables-after-the-services-have-started)
8. [Known limitations](#known-limitations)

## Strategy

**Decision (PETPLAT-24): Spring Boot auto-initialization, no separate migration tool or Job.**

- Each of the three database services (`customers-service`, `visits-service`, `vets-service`) runs its own `db/mysql/schema.sql` and then `db/mysql/data.sql` at startup when the `mysql` Spring profile is active.
- This is controlled by the `mysql` profile section of the shared `application.yml` in the configuration repository that the config server reads (`spring.sql.init.mode: ALWAYS`, `schema-locations: classpath*:db/mysql/schema.sql`, `data-locations: classpath*:db/mysql/data.sql`).
- The scripts are safe to run on every start: tables use `CREATE TABLE IF NOT EXISTS` and all seed rows use `INSERT IGNORE`.
- No Flyway, Liquibase or database init Job exists in the application repository, and none is added. Hibernate `ddl-auto` is `none`.

Why not a manual or Job-based approach: the application already ships idempotent scripts and runs them itself, which matches the technical specification. A manual step would add an operator task with no benefit for this project.

## Database and schema scripts

One shared database, `petclinic`, on RDS instance `petclinic-{env}-mysql`. The RDS module creates it (`db_name = "petclinic"`), and every `schema.sql` also begins with `CREATE DATABASE IF NOT EXISTS petclinic; USE petclinic;`. All three services use the same database because `visits.pet_id` has a foreign key to `pets.id`.

Script locations, relative to the application repository (read-only for this project):

| Service | Schema script | Seed script | Tables created |
|---------|---------------|-------------|----------------|
| customers-service | `spring-petclinic-customers-service/src/main/resources/db/mysql/schema.sql` | `.../db/mysql/data.sql` | `types`, `owners`, `pets` |
| vets-service | `spring-petclinic-vets-service/src/main/resources/db/mysql/schema.sql` | `.../db/mysql/data.sql` | `vets`, `specialties`, `vet_specialties` |
| visits-service | `spring-petclinic-visits-service/src/main/resources/db/mysql/schema.sql` | `.../db/mysql/data.sql` | `visits` |

Seven tables in total. The `hsqldb` scripts in the same repository are for the default in-memory database and tests, and are not used on RDS.

## Initialization order

1. **customers-service** creates `types`, `owners` and `pets`.
2. **vets-service** creates its three tables (independent of the others).
3. **visits-service** creates `visits`, which has `FOREIGN KEY (pet_id) REFERENCES pets(id)`.

`visits-service` must initialize after `customers-service`. If `visits` runs first, its `schema.sql` fails on the missing `pets` table, and its `data.sql` references pet IDs that the customers seed data creates. Deploy and start customers-service before visits-service. A failed start would be retried by Kubernetes and succeed once `pets` exists, but the order should be deliberate rather than relying on restarts. The general startup order (config server, discovery server, then the rest) is separate; see the spec's init container section.

## Datasource configuration

The upstream `mysql` profile hardcodes a local development database:

| Property | Upstream value | Required on EKS |
|----------|----------------|-----------------|
| `spring.datasource.url` | `jdbc:mysql://localhost:3306/petclinic?allowPublicKeyRetrieval=true&useSSL=false` | `jdbc:mysql://{rds-endpoint}:3306/petclinic` |
| `spring.datasource.username` | `root` | `username` key of the `petclinic/{env}/rds-credentials` secret |
| `spring.datasource.password` | `petclinic` (a development default, never use) | `password` key of the same secret |

The container image sets only `SPRING_PROFILES_ACTIVE=docker`. For the three database services the deployment must set:

| Environment variable | Value | Source |
|----------------------|-------|--------|
| `SPRING_PROFILES_ACTIVE` | `docker,mysql` | Helm values (per service). `vets-service` also sets `spring.profiles.active: production` in its own `application.yml`; the environment variable takes precedence. |
| `SPRING_DATASOURCE_URL` | `jdbc:mysql://{rds-endpoint}:3306/petclinic` | ConfigMap, built from the `rds_endpoint` Terraform output |
| `SPRING_DATASOURCE_USERNAME` | `petclinic` | Kubernetes Secret created by the ExternalSecret |
| `SPRING_DATASOURCE_PASSWORD` | the generated password | Kubernetes Secret created by the ExternalSecret |

Get the endpoint without touching any secret:

```bash
terraform -chdir=terraform/environments/{env} output -raw rds_endpoint
```

The configuration repository sets `allow-override: true` and `override-none: true`, so local environment variables are expected to take precedence over the remote `mysql` properties. **This has not been tested on a running service.**

**Never put the password in a ConfigMap, Helm values, a manifest or a command line.** It comes only from the ExternalSecret that reads `petclinic/{env}/rds-credentials` from AWS Secrets Manager.

## Kubernetes implementation (not done yet)

This document defines what the deployment needs. The manifests that implement it do not exist yet and are created in later stories:

| Item | Story |
|------|-------|
| ExternalSecret for the RDS credentials (Kubernetes Secret `rds-credentials`) | PETPLAT-35 |
| ConfigMap with the JDBC URL and profile settings | PETPLAT-39 to PETPLAT-41 |
| Helm chart and per-service values (`helm-values/{service}.yaml`) | PETPLAT-107, PETPLAT-108 |
| Deploy to dev and verify the services start against RDS | PETPLAT-48 |

Until those exist, no application service uses the database; only the temporary test pod has connected to it.

## Verification status

| Check | Status |
|-------|--------|
| RDS instance `available`, private, encrypted | Verified (PETPLAT-26) |
| DNS and TCP 3306 from a pod on the EKS nodes | Verified (PETPLAT-26) |
| MySQL authentication with the Secrets Manager credentials from an EKS pod | Verified (PETPLAT-26) |
| Schema scripts run against the dev RDS database, 7 tables present | Verified (2026-11-25, see below) |
| Seed data loaded | **Not done** (`data.sql` was not executed; all tables have 0 rows) |
| A service connects to RDS with the `mysql` profile and environment overrides | **Unverified** (no service has been deployed) |

### Dev initialization record (2026-11-25)

Dev only. Run once, by hand, from the temporary test pod `rds-conn-test-2` in the `default` namespace, with the RDS master credentials passed through standard input (never as arguments). Prod has not been initialized.

| Order | Script | Result |
|-------|--------|--------|
| 1 | customers-service `db/mysql/schema.sql` | Succeeded |
| 2 | vets-service `db/mysql/schema.sql` | Succeeded |
| 3 | visits-service `db/mysql/schema.sql` | Succeeded |

The scripts were executed unmodified, and no `data.sql` was executed. A read-only query afterwards found:

- **Tables:** all seven exist in the `petclinic` database: `types`, `owners`, `pets`, `vets`, `specialties`, `vet_specialties`, `visits`.
- **Engine:** all are InnoDB.
- **Foreign keys:** the five expected constraints are present: `pets` to `owners`, `pets` to `types`, `vet_specialties` to `vets`, `vet_specialties` to `specialties`, and `visits` to `pets` (the cross-service constraint).
- **Rows:** zero in every table, because `data.sql` was not executed.

This record shows that the database accepts the schema scripts. It does not show that an application service can connect and initialize itself. When the services start with the `mysql` profile, `mode: ALWAYS` re-runs each `schema.sql` (a no-op, because every statement is `IF NOT EXISTS`) and then runs `data.sql`, which loads the seed rows.

## Procedure: Check the tables after the services have started

**When:** after customers-service, vets-service and visits-service have started against RDS in `{env}` (PETPLAT-48).
**Who:** an operator with `kubectl` access to the cluster and `secretsmanager:GetSecretValue` on the secret.
**Time:** about 5 minutes.

**Steps:**
1. Confirm the three services are `Ready`:
   ```bash
   kubectl get pods -n petclinic-{env}
   ```
2. Start a temporary client pod (arm64, non-root) and wait for it:
   ```bash
   kubectl run rds-check --image=mysql:8.0 --restart=Never -n petclinic-{env} --overrides='{"spec":{"automountServiceAccountToken":false,"nodeSelector":{"kubernetes.io/arch":"arm64"},"securityContext":{"runAsNonRoot":true,"runAsUser":999,"seccompProfile":{"type":"RuntimeDefault"}},"containers":[{"name":"rds-check","image":"mysql:8.0","command":["sleep","600"],"securityContext":{"allowPrivilegeEscalation":false,"capabilities":{"drop":["ALL"]}},"resources":{"requests":{"cpu":"50m","memory":"64Mi"},"limits":{"cpu":"250m","memory":"256Mi"}}}]}}'
   kubectl wait --for=condition=Ready pod/rds-check -n petclinic-{env} --timeout=180s
   ```
3. List the tables. The credentials travel through standard input only, never as arguments. The extraction writes bytes so that Windows does not add carriage returns:
   ```bash
   aws secretsmanager get-secret-value --secret-id petclinic/{env}/rds-credentials --region eu-central-1 --query SecretString --output text \
    | python -I -c "import sys,json;d=json.load(sys.stdin);sys.stdout.buffer.write((d['username']+'\n'+d['password']+'\n').encode())" \
    | kubectl exec -i -n petclinic-{env} rds-check -- bash -c 'read -r U; read -r P; MYSQL_PWD="$P" mysql -h {rds-endpoint} -u "$U" -N -e "SHOW TABLES;" petclinic; unset P U'
   ```
4. Delete the temporary pod:
   ```bash
   kubectl delete pod rds-check -n petclinic-{env}
   ```

**Verify:**
- The output lists exactly seven tables: `owners`, `pets`, `specialties`, `types`, `vet_specialties`, `vets`, `visits`. In dev they already exist from the manual initialization above, so this list alone does not prove that a service initialized the database. To confirm that the services did their part, also check that the seed rows are now present (for example `SELECT COUNT(*) FROM types;` is greater than zero), and look for a service connection in the service logs.

**Rollback:**
- The procedure only reads. If the tables are missing, check the service logs for SQL initialization errors (most often `visits-service` started before `customers-service`) and restart the failing service after `customers-service` is running.

## Known limitations

- **Master credentials in the services.** The specification defines one master user, so the services connect with it. A separate least-privilege application user is not created. Adding one would need a one-time SQL step and is not part of PETPLAT-24.
- **No in-transit encryption setting yet.** The upstream URL uses `useSSL=false`. The URL documented above omits it, but the TLS requirement (for example `sslMode=REQUIRED`) is a decision for the deployment stories and has not been tested.
- **Upstream configuration.** The config server reads the public upstream configuration repository. A change there (for example a different `mysql` profile) changes the behavior described here. This document was written from its `main` branch on 2026-11-25. Pinning or forking that repository is a separate decision.
- **Initialization runs on every start.** `mode: ALWAYS` re-runs both scripts each time. The scripts are idempotent, but they never update or remove existing rows. The seed data is development sample data.
- **Free Plan backup limit.** The dev RDS instance keeps only 1 day of automated backups on the current AWS Free Plan, so there is little history to restore the seeded data from.
- **No schema migrations.** There is no migration tool. A schema change in a new application version is not applied to existing tables because the scripts only create missing tables.
