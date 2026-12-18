# Secure delivery pipeline

A GitHub Actions pipeline that tests and security-scans every change, then releases it to AWS Lambda with a canary rollout and automatic rollback.

**Status:** the local gates work and are tested. The AWS deploy, canary and rollback are designed but not yet run live. Sections marked *pending* are filled in once that happens.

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
- **Workflow rules are tested.** Tests fail the build if an action is unpinned or a non-deploy job requests AWS access.

## Run the tests

```bash
python -m pip install -r requirements-dev.txt
python -m pytest                      # unit, scenario and gate tests
E2E_DOCKER=1 python -m pytest tests/e2e/test_container.py   # needs Docker running
```

The scenario tests cover routing, the fault switch, canary version reporting and health during a fault. The container tests run the built image the way Lambda does. The gate tests check that Checkov blocks an unsafe bucket and passes the real infrastructure.

## Reuse

The reusable workflow is `.github/workflows/deliver.yml`. It takes these inputs:
- `function_name`, `aws_region`, `inject_fault`

and these secrets:
- `AWS_ROLE_ARN`, `ECR_REPOSITORY_URL`, `FUNCTION_URL`

The test, scan and build jobs work for any project that builds a Docker image. The deploy job only fits Lambda container images.

## Demo and cost controls *(pending AWS)*

- **Kill switch:** set the function's reserved concurrency to 0, which makes it return 429 until it's removed.
- **Teardown:** `terraform -chdir=infra destroy`. The state bucket and budget are kept on purpose.
- **Budget:** a $5 alert. It warns but does not stop charges.
