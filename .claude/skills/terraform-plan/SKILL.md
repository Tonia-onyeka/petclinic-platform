---
name: terraform-plan
description: Run terraform init + plan for an environment and show summary
disable-model-invocation: true
argument-hint: "[env]"
---

# /terraform-plan [env]

Run Terraform init and plan for the specified environment.

## Arguments

- `env` — Target environment: `dev` or `prod` (default: `dev`)

## Steps

1. Determine the environment directory:
   - `dev` → `terraform/environments/dev/`
   - `prod` → `terraform/environments/prod/`

2. Run `terraform init` against the environment directory. Use `-chdir`, never `cd`, so the shell stays at the project root (Claude Code resolves hook paths from the shell's working directory):
   ```bash
   terraform -chdir=terraform/environments/{env} init -input=false
   ```

3. Run `terraform plan` and save the plan to a **unique, timestamped filename**. Never write to `plan.out` (or any other existing file): a saved plan is a reviewed artifact and must not be overwritten. Run this as one shell command, so the existence check, the plan, and the printed filename all use the same name. `-out` is resolved relative to the `-chdir` directory:
   ```bash
   PLAN_FILE="plan-$(date -u +%Y%m%dT%H%M%SZ).out"
   if [ -e "terraform/environments/{env}/$PLAN_FILE" ]; then
     echo "STOP: terraform/environments/{env}/$PLAN_FILE already exists. Ask the user to confirm before continuing."
   else
     terraform -chdir=terraform/environments/{env} plan -input=false -out="$PLAN_FILE" && echo "SAVED PLAN FILE: terraform/environments/{env}/$PLAN_FILE"
   fi
   ```
   If the STOP message appears, no plan was run: stop and ask the user for confirmation instead of overwriting the file. Report the exact `SAVED PLAN FILE:` filename to the user.

3b. Apply is a **separate, manual step** and is never part of this skill. Apply only the exact filename reported in step 3, substituted literally (for example `plan-20261118T194500Z.out`). Do not use a glob, `plan.out`, or a name recalled from memory:
   ```bash
   terraform -chdir=terraform/environments/{env} apply plan-<EXACT-TIMESTAMP>.out
   ```

4. Show a summary of the plan output:
   - Resources to add, change, destroy
   - Any warnings or errors
   - Highlight any resources being destroyed (these need careful review)

5. If the plan shows destroys, warn the user explicitly:
   ```
   WARNING: This plan will DESTROY {N} resource(s). Review carefully before applying.
   ```

## Important

- Always save the plan with `-out` to a unique timestamped file so the exact plan can be applied later
- Never overwrite an existing plan file; `plan.out` in `terraform/environments/dev/` is a preserved reviewed plan and must not be touched by this skill
- Never run apply automatically — this skill only plans
- If init fails, show the error and suggest fixes (missing backend, provider issues)
