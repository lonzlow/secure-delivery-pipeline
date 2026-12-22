# AWS-ready: design

Date: 2026-12-22
Status: written under the owner's instruction to work without stopping until only the AWS account is missing. Calls marked *(builder)* were made without asking and are open to change.

## Intent

Finish everything in the secure delivery pipeline that does not need an AWS account, and prove as much of the rest as possible offline. When the account exists, the owner runs one setup script and merges nothing by hand.

## The goal, as checks

The work is finished when all of these hold on one branch:

1. The Lambda, CodeDeploy, IAM, budget and deploy-job drafts (PRs 8, 9 and 10) are combined, and all gates pass.
2. Merging that branch before AWS exists leaves `main` green.
3. `terraform test` checks the plan offline, with no credentials.
4. The deploy job's shell steps are run in tests against fake `aws` and `docker` commands: clean release, re-run, smoke-test failure, rollback.
5. The setup script has been rehearsed from start to finish against a local fake AWS (moto).
6. The image passes Trivy with no accepted findings.
7. The README and `docs/PROGRESS.md` list exactly what is left, and every item needs AWS.

## Non-goals

- Anything that needs the real account: the live canary, the rollback proof, run links.
- New features. No dashboards, no second environment.
- Merging to `main`. That is the owner's click.

## Problems found in the drafts

| Problem | Effect | Fix |
|---|---|---|
| CodeDeploy policy ARN lacks `service-role/` | First `terraform apply` fails | Correct the ARN |
| Deploy job runs on every push to `main` | `main` is red until AWS exists | Run it only when the repository variable `DEPLOY_ENABLED` is `true` |
| Traffic step relies on code after a failing command, but Actions runs `bash -e` | On rollback the step dies early and leaves the traffic loop running | Stop the loop with a `trap` |
| ECR has no policy for Lambda, and the pipeline role lacks `ecr:GetDownloadUrlForLayer` | Updating the function's image can be refused | Add a repository policy and the permission |
| Terraform adds public URL permissions that the AWS provider also adds, one with the same ID | First apply can fail with a conflict. Found in the rehearsal | Remove both resources |
| Update commands print the AWS account ID | It shows in public logs | Mask it |
| Role limits `StopDeployment` to an ARN, but AWS defines no resource type for it | A cancelled canary may carry on | Allow it on `*` |
| `github_repository` variable is required but unused | Pointless prompt | Remove it |
| README says teardown keeps the budget | Wrong: `terraform destroy` removes it | Correct the README |
| Base image pinned by digest with no tag | Dependabot PR 2 moves Python 3.13 to 3.15 | Pin `python:3.13@sha256:...` |
| `dnf update` is locked to the image's own release | OS fixes never installed, 27 findings accepted | `--releasever=latest`, and remove `pip` from the final image |

## Approaches

| | Trade-off |
|---|---|
| **A. One branch, one setup script, offline rehearsal** *(chosen)* | One review. The script is more code, but it can be rehearsed. |
| B. Leave three drafts and write a longer runbook | No new code, but about 15 manual steps that nobody has tried. |
| C. Terraform for everything, including the state bucket | Needs a second state and still cannot push the first image. |

## How it works

**Deploy switch.** `if: github.ref == 'refs/heads/main' && vars.DEPLOY_ENABLED == 'true'`. A skipped job leaves the run green. The setup script sets the variable last, so a half-finished setup never deploys.

**Setup script** *(builder)*. `scripts/go-live.sh <account-id> <budget-email>`, run in Git Bash. It can be run again safely. In order:

1. Check the signed-in account equals `<account-id>`, and stop if not. The owner's laptop has profiles for other accounts, so this check matters.
2. Create the state bucket `sdp-tfstate-<account-id>`: versioned, encrypted, private.
3. Write `infra/terraform.tfvars` (gitignored) with the email and the OIDC subject. The subject prefix is read from GitHub.
4. Apply only the ECR repository, then build and push the `bootstrap` image if it is missing.
5. Apply the rest. Terraform shows its plan and the owner types `yes`.
6. Check that the public URL answers.
7. Set the three GitHub secrets, then `DEPLOY_ENABLED=true`.

**Credentials** *(builder)*. `aws login` gives short-lived credentials from a console sign-in. The script uses a new profile, `sdp-personal`, because an old profile's stored key could be used instead of the new sign-in. This replaces the earlier plan of an admin user with an access key, and matches the original spec.

**Offline checks.**

- `infra/tests/plan.tftest.hcl` uses Terraform's mock provider. It checks the trust policy, the alarm, the rollback events and the policy ARN. It runs in `scan-infra`.
- `tests/test_deploy_steps.py` pulls the deploy job's `run:` blocks out of `deliver.yml` and runs them with fake commands. It needs `bash` and `jq`, so the Docker test stage installs `jq`.
- The moto rehearsal is a one-time check, not kept in the repo *(builder)*. It would add a heavy dependency for something that runs once.

## What offline checks cannot show

moto does not enforce IAM, shift real traffic or raise real alarms. The permissions, the canary and the rollback are only proven by the first live release.
