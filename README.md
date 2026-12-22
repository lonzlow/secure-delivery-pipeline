# Secure delivery pipeline

A GitHub Actions pipeline that tests and security-scans every change, then releases it to AWS Lambda with a canary rollout and automatic rollback.

**Status:** the gates run on every pull request. The AWS side is built and tested offline, and waits for an AWS account. The canary and rollback have not run live yet, so the lines marked *pending* have no run links.

## How it works

```
Pull request  → tests → Checkov (Terraform) → build image → Trivy (image) → merge allowed
Merge to main → push image to ECR → 10% of traffic to new version → healthy? 100% : roll back
```

## Gates

| Gate | Job | Blocks when |
|---|---|---|
| Tests | `release / test` | any test fails |
| Infrastructure scan | `release / scan-infra` | Checkov finds a risky Terraform setting |
| Build | `release / build` | the image does not build |
| Image scan | `release / scan-image` | Trivy finds fixable HIGH or CRITICAL issues |

**Proof of the gates:**
- Unsafe Terraform is blocked by Checkov: [pull request 4](https://github.com/lonzlow/secure-delivery-pipeline/pull/4). `scan-infra` fails on a public-read bucket with no encryption.
- A vulnerable image is blocked by Trivy: [pull request 5](https://github.com/lonzlow/secure-delivery-pipeline/pull/5). `scan-image` fails on 30 fixable HIGH findings in the base image.
- Rollback and clean release: *pending*, after the AWS deploy.

## Design decisions

- **Lambda over ECS.** The container runs on Lambda with a function URL. It has no always-on server cost, and the canary uses Lambda's weighted alias.
- **No stored AWS keys.** GitHub requests short-lived credentials through OIDC, and only the deploy job can request them.
- **Every action pinned to a commit.** In March 2026, attackers hijacked the Trivy GitHub Action to steal CI secrets. A pinned commit can't be moved by an attacker.
- **Trivy versions checked against the advisory.** The versions used are the ones the advisory lists as safe. The scan ignores vulnerabilities that have no fix yet.
- **The pipeline itself is tested.** Tests fail the build if an action is unpinned or a non-deploy job requests AWS access. The deploy job's shell steps run in tests with fake AWS commands: a clean release, a repeat, a failed smoke test and a rollback. Terraform's plan is checked offline with a mock provider.
- **Security fixes are installed, not waived.** Amazon Linux locks its package manager to the image's own release, so a plain update finds nothing. The build lifts that lock and removes `pip` from the final image. This took the accepted findings from 27 to 0.

## Run the tests

```bash
python -m pip install -r requirements-dev.txt
python -m pytest                      # unit, scenario and gate tests
E2E_DOCKER=1 python -m pytest tests/e2e/test_container.py   # needs Docker running
```

The scenario tests cover routing, the fault switch, canary version reporting and health during a fault. The container tests run the built image the way Lambda does. The gate tests check that Checkov blocks an unsafe bucket and passes the real infrastructure.

## Go live

You need an AWS account, plus the AWS CLI, Terraform, Docker and the GitHub CLI. On Windows, run these in Git Bash.

```bash
aws login --profile sdp-personal --region ap-southeast-2
scripts/go-live.sh <aws-account-id> <budget-alert-email>
gh workflow run pipeline.yml --ref main
```

The script stops if you are signed in to a different account. It saves the region and adds an `sdp-terraform` profile that keeps Terraform signed in. Then it creates the state bucket, applies the Terraform (you confirm each plan), pushes the first image, checks the public URL and stores the GitHub secrets. Its last step sets the repository variable `DEPLOY_ENABLED` to `true`. Until then the deploy job is skipped and `main` stays green. If it stops halfway, run it again.

**Rollback demo:** `gh workflow run pipeline.yml --ref main -f inject_fault=true`. The run should go red and the old version should stay live.

If a release rolls back when nothing is wrong with it, check whether the alarm was already on:

```bash
aws cloudwatch describe-alarms --alarm-names secure-delivery-demo-errors --query "MetricAlarms[0].StateValue" --profile sdp-personal
```

## Cost controls

Expected cost is under $1 a month. A $5 budget sends an email, but it does not stop charges.

- **Kill switch:** stops the public URL at once. It returns 429 until you undo it.

  ```bash
  aws lambda put-function-concurrency --function-name secure-delivery-demo --reserved-concurrent-executions 0 --profile sdp-personal
  aws lambda delete-function-concurrency --function-name secure-delivery-demo --profile sdp-personal   # undo
  ```

- **Teardown:** turn deploys off, then destroy everything. This removes the budget alert too. The state bucket stays, and you delete it by hand.

  ```bash
  gh variable set DEPLOY_ENABLED --body false
  AWS_PROFILE=sdp-terraform terraform -chdir=infra destroy
  ```

## Reuse

The reusable workflow is `.github/workflows/deliver.yml`. Call it at a pinned commit.

- **Inputs:** `function_name`, `aws_region`, `inject_fault`
- **Secrets:** `AWS_ROLE_ARN`, `ECR_REPOSITORY_URL`, `FUNCTION_URL`
- **Repository variable:** `DEPLOY_ENABLED`, set to `true` when AWS is ready
- **Files the calling repo needs:** a `Dockerfile` with `test` and `final` stages, an `infra/` folder, and a `.trivyignore.yaml` (it can hold empty lists)

The test, scan and build jobs work for any project that builds a Docker image. The deploy job only fits Lambda container images.
