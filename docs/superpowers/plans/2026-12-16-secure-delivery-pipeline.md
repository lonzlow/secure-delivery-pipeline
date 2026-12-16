# Secure delivery pipeline Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A public GitHub Actions pipeline that tests, scans and canary-releases a Lambda container image to AWS, and rolls back automatically when errors rise.

**Architecture:** A reusable workflow (`deliver.yml`) runs gate jobs (tests, Checkov, Trivy) on every change. On `main` it then pushes the image to ECR and shifts Lambda traffic with CodeDeploy's 10% canary, rolling back on a CloudWatch alarm. Terraform provisions AWS and the owner applies it from a laptop. GitHub signs into AWS with OIDC, so no keys are stored.

**Tech Stack:** Python 3.13 (Lambda container base image, standard library only), pytest, PyYAML, Docker, GitHub Actions, Terraform 1.10+ with the AWS provider, Checkov, Trivy, AWS Lambda, ECR, CodeDeploy, CloudWatch, AWS CLI.

**Spec:** `docs/superpowers/specs/2026-12-16-secure-delivery-pipeline-design.md`

## Global Constraints

- Region: `ap-southeast-2`.
- Function name `secure-delivery-demo` is used for the Lambda function, ECR repo, CodeDeploy app and deployment group.
- Alias: `live`. Deployment config: `CodeDeployDefault.LambdaCanary10Percent5Minutes`.
- Alarm: Lambda `Errors`, Sum of 3 or more in one 60-second period, on the `live` alias.
- ECR tags immutable, keep the last 10 images. Log retention 14 days. Budget $5 per month.
- Lambda image: `x86_64` only, built with `--provenance=false`.
- Every `uses:` line names a full 40-character commit SHA.
- Never use trivy-action tags or Trivy binaries from v0.69.4 to v0.69.6 (GHSA-69fq-xp46-6x23).
- Only the `deploy` job has `id-token: write`. Every other job has `permissions: {contents: read}` and no secrets.
- No long-lived AWS keys in GitHub, in code, or in chat.
- The repo becomes public only after the owner says go (Task 5).

## Review Focus

1. A request with a query string, or an unknown path or method such as `POST /`: routes by path, returns 404, never crashes. Pinned by Task 1 tests.
2. `APP_VERSION` not set: the version reads `unknown`, no crash. Pinned by Task 1.
3. Two merges to `main` close together: deploys queue and never overlap. Pinned by Task 10.
4. Trivy finds a HIGH vulnerability with no fix yet: the build does not block. Pinned by Task 4.
5. A job other than `deploy` asks GitHub for an AWS token: the workflow test fails. Pinned by Task 4.

---

### Task 1: Sample app and its tests

**Files:**
- Create: `app/__init__.py` (empty), `app/handler.py`, `tests/test_handler.py`, `pyproject.toml`, `requirements-dev.txt`, `.gitignore`

**Interfaces:**
- Produces: `app.handler.handler(event: dict, context) -> dict`. Returns `{"statusCode": int, "headers": {"content-type": "application/json"}, "body": str}`. Reads `rawPath` and `requestContext.http.method` from a Function URL (payload v2.0) event. Reads `APP_VERSION` (default `"unknown"`) and `INJECT_FAULT` at request time, not at import.
- `pyproject.toml` sets `[tool.pytest.ini_options] pythonpath = ["."]`. `requirements-dev.txt` holds `pytest` only for now.

- [ ] **Step 1: Initialise the repo**

Run `git init` in the project folder. Write `.gitignore` covering `.terraform/`, `*.tfstate*`, `terraform.tfvars`, `__pycache__/`, `.pytest_cache/`.

- [ ] **Step 2: Write the failing tests in `tests/test_handler.py`**

```python
import json
import pytest
from app.handler import handler

def event(method, path, query=""):
    return {"rawPath": path, "rawQueryString": query,
            "requestContext": {"http": {"method": method}}}

@pytest.fixture(autouse=True)
def clean_env(monkeypatch):
    monkeypatch.delenv("APP_VERSION", raising=False)
    monkeypatch.delenv("INJECT_FAULT", raising=False)

def test_root_reports_app_and_version(monkeypatch):
    monkeypatch.setenv("APP_VERSION", "42")
    r = handler(event("GET", "/"), None)
    assert r["statusCode"] == 200
    assert json.loads(r["body"]) == {"app": "secure-delivery-demo", "version": "42"}

def test_health_ok():
    assert handler(event("GET", "/health"), None)["statusCode"] == 200

def test_unknown_path_and_method_return_404():
    assert handler(event("GET", "/nope"), None)["statusCode"] == 404
    assert handler(event("POST", "/"), None)["statusCode"] == 404

def test_query_string_is_ignored():
    assert handler(event("GET", "/health", "x=1"), None)["statusCode"] == 200

def test_missing_version_reports_unknown():
    assert json.loads(handler(event("GET", "/"), None)["body"])["version"] == "unknown"

def test_fault_breaks_root_only(monkeypatch):
    monkeypatch.setenv("INJECT_FAULT", "true")
    with pytest.raises(RuntimeError):
        handler(event("GET", "/"), None)
    assert handler(event("GET", "/health"), None)["statusCode"] == 200
```

- [ ] **Step 3: Run the tests and confirm they fail**

Run: `python -m pip install -r requirements-dev.txt; python -m pytest -v`
Expected: collection error, `ModuleNotFoundError: No module named 'app.handler'`.

- [ ] **Step 4: Implement `app/handler.py`**

One `handler` function and one `_respond(status, payload)` helper that returns the dict shape above with `json.dumps` for the body. Route on method and path exactly as the spec says: `GET /` checks `INJECT_FAULT == "true"` first and raises `RuntimeError("injected fault")`, `GET /health` returns `{"status": "ok"}`, anything else returns 404.

- [ ] **Step 5: Run the tests and confirm they pass**

Run: `python -m pytest -v`
Expected: `6 passed`.

- [ ] **Step 6: Commit**

```bash
git add . && git commit -m "feat: sample Lambda API with fault switch and tests"
```

---

### Task 2: Dockerfile with test and final stages

**Files:**
- Create: `Dockerfile`, `.dockerignore`

**Interfaces:**
- Consumes: Task 1 (`app/`, `tests/`, `pyproject.toml`, `requirements-dev.txt`).
- Produces: stage `test` (runs pytest, fails the build on a failing test) and stage `final` (CMD `app.handler.handler`, no dev dependencies).

- [ ] **Step 1: Confirm the base image tag exists**

Run: `docker pull public.ecr.aws/lambda/python:3.13`
Expected: pull succeeds. If not, use the newest `3.13` tag and note it in a one-line Dockerfile comment.

- [ ] **Step 2: Write the Dockerfile**

`base` is `FROM public.ecr.aws/lambda/python:3.13` with `WORKDIR ${LAMBDA_TASK_ROOT}`. `test` extends `base`, installs `requirements-dev.txt`, copies `app`, `tests` and `pyproject.toml`, then `RUN python -m pytest -q`. `final` extends `base`, copies only `app`, and sets `CMD ["app.handler.handler"]`. `.dockerignore` excludes `.git`, `.venv`, `infra`, `docs`.

- [ ] **Step 3: Run the test stage**

Run: `docker build --target test -t secure-delivery-test .`
Expected: build succeeds, output ends with `6 passed`.

- [ ] **Step 4: Run the final stage locally**

Run: `docker build --target final -t secure-delivery-demo:local .` then `docker run --rm -d -p 9000:8080 --name sdp secure-delivery-demo:local`. Send:

```bash
curl -s -XPOST http://localhost:9000/2015-03-31/functions/function/invocations -d '{"rawPath":"/","rawQueryString":"","requestContext":{"http":{"method":"GET"}}}'
```

Expected: JSON containing `"app": "secure-delivery-demo"`. Then `docker stop sdp`.

- [ ] **Step 5: Commit**

```bash
git add Dockerfile .dockerignore && git commit -m "feat: Dockerfile with test and final stages"
```

---

### Task 3: Terraform skeleton and ECR repository

**Files:**
- Create: `infra/versions.tf`, `infra/variables.tf`, `infra/ecr.tf`, `infra/outputs.tf`

**Interfaces:**
- Variables: `region` (default `"ap-southeast-2"`), `function_name` (default `"secure-delivery-demo"`), `github_repository` (`"OWNER/REPO"`, no default), `budget_email` (no default; set in the gitignored `terraform.tfvars`).
- Produces: `aws_ecr_repository.app`, named `var.function_name`, tags `IMMUTABLE`, scan on push, `force_delete = true` so the demo can be destroyed. Lifecycle policy keeps the last 10 images. Output `ecr_repository_url`.
- Terraform uses local state until Task 7. This task validates only and applies nothing.

- [ ] **Step 1: Write the files**

`versions.tf` requires Terraform `>= 1.10` and the current major version of the `hashicorp/aws` provider. The ECR resource carries `#checkov:skip=CKV_AWS_136:AWS-managed encryption; a customer key costs extra` inside its block, as the spec's Checkov rule requires.

- [ ] **Step 2: Validate**

Run: `terraform -chdir=infra init -backend=false` then `terraform -chdir=infra validate` and `terraform fmt -check -recursive infra`.
Expected: `Success! The configuration is valid.` and no formatting diff.

- [ ] **Step 3: Scan with Checkov**

Run: `pip install checkov` then `checkov -d infra --framework terraform`.
Expected: `Failed checks: 0`. Any failure is either fixed or given an inline skip with a reason.

- [ ] **Step 4: Commit**

```bash
git add infra && git commit -m "infra: ECR repository, validated and Checkov-clean"
```

---

### Task 4: Gate jobs and workflow tests

**Files:**
- Create: `.github/workflows/deliver.yml`, `.github/workflows/pipeline.yml`, `tests/test_workflow.py`, `.trivyignore.yaml`
- Modify: `requirements-dev.txt` (add `pyyaml`)

**Interfaces:**
- `deliver.yml` is `on: workflow_call`. Inputs: `function_name` (default `secure-delivery-demo`), `aws_region` (default `ap-southeast-2`), `inject_fault` (boolean, default false). Secrets: `AWS_ROLE_ARN`, `ECR_REPOSITORY_URL`, `FUNCTION_URL`.
- Jobs: `test`, `scan-infra`, `build`, `scan-image`. Task 10 adds `deploy`.
- `build` uploads artifact `image` containing `image.tar`. `scan-image` and `deploy` consume it.
- `pipeline.yml` triggers on push to `main`, on pull requests, and on `workflow_dispatch` with `inject_fault` (boolean). It calls `./.github/workflows/deliver.yml`, passes the three secrets explicitly (not `inherit`), and sets its own `permissions: {contents: read, id-token: write}`.
- Gate-job check names appear as `release / test`, `release / scan-infra`, `release / build`, `release / scan-image`, because the caller job is named `release`.

- [ ] **Step 1: Write the failing tests in `tests/test_workflow.py`**

```python
import re
from pathlib import Path
import yaml

WF = Path(".github/workflows/deliver.yml")

def jobs():
    return yaml.safe_load(WF.read_text())["jobs"]

def test_every_action_pinned_to_full_sha():
    for u in re.findall(r"uses:\s*(\S+)", WF.read_text()):
        if not u.startswith("./"):
            assert re.search(r"@[0-9a-f]{40}$", u), u

def test_only_deploy_requests_aws_token():
    for name, job in jobs().items():
        if name != "deploy":
            assert job["permissions"] == {"contents": "read"}, name

def test_trivy_ignores_unfixed_vulnerabilities():
    steps = jobs()["scan-image"]["steps"]
    trivy = [s for s in steps if "trivy-action" in str(s.get("uses", ""))]
    assert trivy and str(trivy[0]["with"]["ignore-unfixed"]).lower() == "true"
```

Run `python -m pytest tests/test_workflow.py -v`. Expected: 3 failures, `FileNotFoundError` for `deliver.yml`.

- [ ] **Step 2: Write `deliver.yml` gate jobs**

- `test`: `docker build --target test .`
- `scan-infra`: `setup-terraform`, `terraform fmt -check -recursive infra`, `terraform -chdir=infra init -backend=false`, `terraform -chdir=infra validate`, then Checkov pinned to a version recorded in the file.
- `build`: `needs: test`. Runs `docker buildx build --provenance=false --platform linux/amd64 --target final --output type=docker,dest=image.tar .` and uploads `image.tar` as artifact `image`.
- `scan-image`: `needs: build`. Downloads `image`, runs `aquasecurity/trivy-action` with `input: image.tar`, `scanners: vuln,secret`, `severity: HIGH,CRITICAL`, `ignore-unfixed: true`, `exit-code: '1'`, and a Trivy binary `version` after 0.69.3 (see note below).
- Every job sets its own `permissions: {contents: read}`. The caller grants `id-token: write`, so without this line a gate job would inherit the token.
- Look up each action's SHA with `gh api repos/OWNER/REPO/commits/TAG --jq .sha`, and put the tag name in a trailing comment.

**Trivy note:** the action at `ed142fd0673e97e23eac54620cfb913e5ce36c25` (tag v0.36.0, published 2026-04-22) postdates the March 2026 compromise. The Trivy binary should be a release published after 2026-03-24 and not in the malicious range. At the time of writing that is v0.77.0 (2026-12-01). Confirm both against GHSA-69fq-xp46-6x23 before pinning.

- [ ] **Step 3: Write `pipeline.yml`**

Set the triggers, `permissions: {contents: read, id-token: write}`, and one job `release` that calls `./.github/workflows/deliver.yml` with `inject_fault: ${{ inputs.inject_fault || false }}` and the three secrets. Pass `secrets` explicitly.

- [ ] **Step 4: Run the tests and confirm they pass**

Run: `python -m pytest -v`
Expected: 9 passed (6 handler, 3 workflow).

- [ ] **Step 5: Lint the workflows**

Run: `docker run --rm -v "$PWD:/repo" -w /repo rhysd/actionlint:latest`
Expected: no output and exit 0.

- [ ] **Step 6: Commit**

```bash
git add .github tests requirements-dev.txt .trivyignore.yaml && git commit -m "ci: gate jobs for tests, Checkov and Trivy, with workflow tests"
```

---

### Task 5: Public repository, branch protection and security settings

**Gate:** the owner confirms the repo may go public. Stop and ask before step 1.

**Files:**
- Create: `.github/dependabot.yml` (ecosystems: `github-actions`, `docker`, `pip`, `terraform`, weekly)

- [ ] **Step 1: Create the public repo and push**

Run: `gh repo create secure-delivery-pipeline --public --source=. --remote=origin --push`

- [ ] **Step 2: Turn on secret scanning and push protection**

Run: `gh api -X PATCH repos/OWNER/secure-delivery-pipeline -f "security_and_analysis[secret_scanning][status]=enabled" -f "security_and_analysis[secret_scanning_push_protection][status]=enabled"`
Expected: the response shows both as `enabled`.

- [ ] **Step 3: Protect `main`**

Require status checks `release / test`, `release / scan-infra`, `release / build` and `release / scan-image`. Block force pushes and deletions. Do not require reviews, because the owner works alone.
Verify: `gh api repos/OWNER/secure-delivery-pipeline/branches/main/protection --jq .required_status_checks.contexts`
Expected: the four check names.

- [ ] **Step 4: Create the `production` environment**

Run `gh api -X PUT repos/OWNER/secure-delivery-pipeline/environments/production` with a deployment branch policy that allows only `main`. Add no required reviewers, because they would block demo runs.

- [ ] **Step 5: Add Dependabot config and commit**

```bash
git add .github/dependabot.yml && git commit -m "chore: Dependabot for actions, images, Python and Terraform"
```

---

### Task 6: Proof pull requests for the two gates

**Files:** branches only. Nothing merges.

- [ ] **Step 1: Unsafe Terraform gets blocked**

Branch `proof/unsafe-terraform`. Add `infra/proof_bucket.tf`: an S3 bucket with a public-read ACL, no encryption, no versioning. Open a PR.
Verify: `gh pr checks` shows `release / scan-infra` failing and the other gates passing.

- [ ] **Step 2: Find a vulnerable base image**

Choose an older Python Lambda base image with fixed HIGH or CRITICAL CVEs. Confirm locally: `trivy image --ignore-unfixed --severity HIGH,CRITICAL --exit-code 1 <image>` exits 1. Also confirm the Python tests pass on it. Otherwise the test gate fails first and the Trivy proof means nothing.

- [ ] **Step 3: Vulnerable image gets blocked**

Branch `proof/old-base`. Set the Dockerfile `base` stage to that image. Open a PR.
Verify: `release / scan-image` fails, `release / test` passes.

- [ ] **Step 4: Keep the evidence**

Leave both PRs open and unmerged. Save their URLs for the README in Task 12.

---

### Task 7: AWS account, state bucket, OIDC, pipeline role and budget

**Prerequisite:** the owner has a paid AWS account and has signed in on the laptop with short-lived credentials (for example `aws sso login`). The current profiles return `InvalidClientTokenId`. Never paste keys into chat or commit them.

**Files:**
- Create: `infra/backend.tf`, `infra/iam.tf`, `infra/budget.tf`, `infra/terraform.tfvars` (gitignored)

**Interfaces:**
- Produces: `aws_iam_openid_connect_provider.github` (URL `https://token.actions.githubusercontent.com`, audience `sts.amazonaws.com`), `aws_iam_role.pipeline` (output `pipeline_role_arn`), `aws_budgets_budget.monthly` ($5, alerts at 80% actual and 100% forecast to `var.budget_email`).
- Pipeline role trust: `token.actions.githubusercontent.com:aud = sts.amazonaws.com` and `token.actions.githubusercontent.com:sub = var.github_oidc_subject`.
- Pipeline role permissions use ARNs built from `var.function_name`. They do not reference resources, so the ordering stays simple.

- [ ] **Step 1: Create the state bucket by CLI (one time)**

Pick `secure-delivery-tfstate-<8 random hex>`. Run:

```bash
aws s3api create-bucket --bucket BUCKET --region ap-southeast-2 --create-bucket-configuration LocationConstraint=ap-southeast-2
aws s3api put-bucket-versioning --bucket BUCKET --versioning-configuration Status=Enabled
aws s3api put-bucket-encryption --bucket BUCKET --server-side-encryption-configuration '{"Rules":[{"ApplyServerSideEncryptionByDefault":{"SSEAlgorithm":"AES256"}}]}'
aws s3api put-public-access-block --bucket BUCKET --public-access-block-configuration BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true
```

- [ ] **Step 2: Add the S3 backend**

`infra/backend.tf` sets `backend "s3"` with the bucket, key `secure-delivery/terraform.tfstate`, region, `encrypt = true` and `use_lockfile = true`. Run `terraform -chdir=infra init`.

- [ ] **Step 3: Read the OIDC subject from GitHub**

Run `gh api repos/OWNER/secure-delivery-pipeline/actions/oidc/customization/sub`. Use the exact format it returns, with the job environment `production`, as `github_oidc_subject` in `terraform.tfvars`. Do not type it from memory.

- [ ] **Step 4: Write `iam.tf`**

Trust policy as in the interfaces above. Inline policy, scoped to the ECR repo, the function, and the CodeDeploy app and group:
- ECR: `ecr:GetAuthorizationToken` on `*`; `BatchCheckLayerAvailability`, `InitiateLayerUpload`, `UploadLayerPart`, `CompleteLayerUpload`, `PutImage`, `DescribeImages`, `BatchGetImage` on the repo ARN.
- Lambda: `UpdateFunctionCode`, `UpdateFunctionConfiguration`, `GetFunction`, `GetFunctionConfiguration`, `PublishVersion`, `GetAlias`, `InvokeFunction` on the function ARN, with and without a `:*` suffix.
- CodeDeploy: `CreateDeployment`, `GetDeployment`, `StopDeployment`, `GetDeploymentConfig`, `GetApplicationRevision`, `RegisterApplicationRevision` on the app and group ARNs.

- [ ] **Step 5: Write `budget.tf`**

`aws_budgets_budget` of type `COST`, `limit_amount "5"`, `limit_unit "USD"`, `time_unit "MONTHLY"`, notifications at ACTUAL 80% and FORECASTED 100%, to `var.budget_email`.

- [ ] **Step 6: Plan and apply**

Run `terraform -chdir=infra plan`, then `terraform -chdir=infra apply`.
Expected: ECR repo, OIDC provider, pipeline role and budget created. Run `terraform -chdir=infra output pipeline_role_arn` to get the ARN.

- [ ] **Step 7: Store the role ARN and ECR URL as GitHub secrets**

Run `gh secret set AWS_ROLE_ARN` and `gh secret set ECR_REPOSITORY_URL` with the values from Terraform outputs. Also run `gh secret set FUNCTION_URL` later, in Task 8.

- [ ] **Step 8: Re-run Checkov and commit**

Run `checkov -d infra --framework terraform`. Fix failures or add reasoned inline skips. Check that `terraform.tfvars` is not staged, then:

```bash
git add infra && git commit -m "infra: state backend, OIDC pipeline role and budget alert"
```

---

### Task 8: Lambda function, alias and public URL

**Files:**
- Create: `infra/lambda.tf`
- Modify: `infra/outputs.tf` (add `function_url`)

**Interfaces:**
- Consumes: `aws_ecr_repository.app.repository_url`.
- Produces: `aws_cloudwatch_log_group.app` (`/aws/lambda/<fn>`, 14 days, created before the function), `aws_iam_role.lambda` (basic execution), `aws_lambda_function.app` (`package_type = "Image"`, `image_uri = "<repo_url>:bootstrap"`, `architectures = ["x86_64"]`, 256 MB, 10 s, `publish = true`, initial env `APP_VERSION=bootstrap` and `INJECT_FAULT=false`), `aws_lambda_alias.live`, `aws_lambda_function_url.app` (qualifier `live`, auth `NONE`), output `function_url`.
- Lifecycle `ignore_changes` on the function's `image_uri`, `environment`, and the alias's `function_version` and `routing_config`. The pipeline owns those.
- Two `aws_lambda_permission` resources, principal `*`, qualifier `live`: `lambda:InvokeFunctionUrl` with `function_url_auth_type = "NONE"`, and `lambda:InvokeFunction` with a condition `lambda:InvokedViaFunctionUrl = true`. The spec requires both since October 2025.
- Checkov findings for the public URL are the expected skips listed in the spec, each with an inline reason.

- [ ] **Step 1: Push the first image by hand**

Run:

```bash
aws ecr get-login-password --region ap-southeast-2 | docker login --username AWS --password-stdin ACCOUNT.dkr.ecr.ap-southeast-2.amazonaws.com
docker buildx build --provenance=false --platform linux/amd64 --target final -t ECR_URL:bootstrap --push .
```

- [ ] **Step 2: Write `lambda.tf`**

Follow the interfaces above.

- [ ] **Step 3: Plan and apply**

Run `terraform -chdir=infra plan` then `terraform -chdir=infra apply`.
Expected: function, alias, URL and permissions created. `terraform -chdir=infra output -raw function_url` prints the URL.

- [ ] **Step 4: Verify the live endpoint**

Run `curl -s FUNCTION_URL` and `curl -s -o /dev/null -w "%{http_code}" FUNCTION_URL/health`.
Expected: `{"app": "secure-delivery-demo", "version": "bootstrap"}` and `200`. Then run `gh secret set FUNCTION_URL` with the URL.

- [ ] **Step 5: Checkov and commit**

Run Checkov, add reasoned skips for the expected public-URL findings, then:

```bash
git add infra && git commit -m "infra: Lambda function, live alias and public URL"
```

---

### Task 9: CodeDeploy application, alarm and rollback wiring

**Files:**
- Create: `infra/deploy.tf`

**Interfaces:**
- Consumes: `aws_lambda_alias.live`.
- Produces: `aws_codedeploy_app.app` (`compute_platform = "Lambda"`, name `var.function_name`), `aws_codedeploy_deployment_group.app` (same name, service role `aws_iam_role.codedeploy` with the `AWSCodeDeployRoleForLambda` managed policy, `deployment_config_name = "CodeDeployDefault.LambdaCanary10Percent5Minutes"`, auto rollback on `DEPLOYMENT_FAILURE` and `DEPLOYMENT_STOP_ON_ALARM`, alarm configuration enabled with `aws_cloudwatch_metric_alarm.errors`).
- `aws_cloudwatch_metric_alarm.errors`: namespace `AWS/Lambda`, metric `Errors`, dimensions `FunctionName = var.function_name` and `Resource = "<fn>:live"`, statistic `Sum`, period 60, 1 evaluation period, threshold 3, `GreaterThanOrEqualToThreshold`, `treat_missing_data = "notBreaching"`.

- [ ] **Step 1: Write `deploy.tf`**

Follow the interfaces above.

- [ ] **Step 2: Plan and apply**

Run `terraform -chdir=infra plan` then `terraform -chdir=infra apply`.

- [ ] **Step 3: Verify the wiring**

Run `aws deploy get-deployment-group --application-name secure-delivery-demo --deployment-group-name secure-delivery-demo --query deploymentGroupInfo.alarmConfiguration`.
Expected: `enabled: true` and the alarm name listed. Then `aws deploy list-deployments --application-name secure-delivery-demo` returns no deployments.

- [ ] **Step 4: Checkov and commit**

```bash
git add infra && git commit -m "infra: CodeDeploy canary group and error alarm"
```

---

### Task 10: Deploy job and its workflow tests

**Files:**
- Modify: `.github/workflows/deliver.yml` (add `deploy`)
- Modify: `tests/test_workflow.py` (add two tests)

**Interfaces:**
- Consumes: artifact `image`, secrets `AWS_ROLE_ARN`, `ECR_REPOSITORY_URL`, `FUNCTION_URL`, inputs `function_name`, `aws_region`, `inject_fault`.
- `deploy`: `needs: [test, scan-infra, build, scan-image]`, `if: github.ref == 'refs/heads/main'`, `environment: production`, `permissions: {contents: read, id-token: write}`, `timeout-minutes: 20`, `concurrency: {group: production-deploy, cancel-in-progress: false}`.

- [ ] **Step 1: Write the failing tests**

Add to `tests/test_workflow.py`:

```python
def test_production_deploys_queue_and_never_overlap():
    c = jobs()["deploy"]["concurrency"]
    assert c["group"] == "production-deploy" and c["cancel-in-progress"] is False

def test_deploy_only_runs_on_main():
    assert "refs/heads/main" in jobs()["deploy"]["if"]
```

Run `python -m pytest tests/test_workflow.py -v`. Expected: 2 failures (`KeyError: 'deploy'`).

- [ ] **Step 2: Write the `deploy` job**

Steps, in order:
1. `aws-actions/configure-aws-credentials` (pinned SHA), with `role-to-assume: ${{ secrets.AWS_ROLE_ARN }}` and the region input.
2. Download artifact `image`, then `docker load -i image.tar`.
3. Log in to ECR with `aws ecr get-login-password`.
4. Push `ECR_URL:$GITHUB_SHA` only if `aws ecr describe-images --image-ids imageTag=$GITHUB_SHA` fails, so a re-run is safe.
5. **Idempotency check:** read the `live` alias's version and its `APP_VERSION` and `INJECT_FAULT` values. If both match this run's `GITHUB_SHA` and `inject_fault`, exit 0. This is the "already live" case from the spec.
6. `aws lambda update-function-code --image-uri ECR_URL:$GITHUB_SHA`, then `aws lambda wait function-updated-v2`.
7. `aws lambda update-function-configuration --environment "Variables={APP_VERSION=$GITHUB_SHA,INJECT_FAULT=<inject_fault>}"`, then wait again.
8. `aws lambda publish-version`, store the result as `NEW`. Store the alias's current version as `CURRENT`.
9. Smoke test: `aws lambda invoke --qualifier $NEW` with a `rawPath: "/health"` payload. Fail if `statusCode` is not 200. Nothing has shifted traffic yet, so a failure here releases nothing.
10. Build the AppSpec with `Name`, `Alias: live`, `CurrentVersion: CURRENT`, `TargetVersion: NEW`. Start `aws deploy create-deployment` with `CodeDeployDefault.LambdaCanary10Percent5Minutes`, and store the deployment ID.
11. Traffic: a background loop that sends `curl` to `FUNCTION_URL` every half second. Stop it in a `trap` or the final step.
12. `aws deploy wait deployment-successful --deployment-id`. Its exit code is the job's result.
13. Cleanup step, `if: ${{ cancelled() || failure() }}`: if a deployment ID was recorded, run `aws deploy stop-deployment --auto-rollback-enabled`, so nothing stays half-shifted.

- [ ] **Step 3: Run the tests**

Run `python -m pytest -v`. Expected: 11 passed.

- [ ] **Step 4: Lint**

Run the actionlint command from Task 4. Expected: no output.

- [ ] **Step 5: Commit**

```bash
git add .github tests && git commit -m "ci: canary deploy job with rollback and serialised production deploys"
```

---

### Task 11: Canary, rollback and clean release proofs

**Files:** none. Run records only.

- [ ] **Step 1: Clean first release**

Merge the work from Tasks 4 and 10 to `main` through a PR.
Verify: the deploy job passes. `aws deploy get-deployment --deployment-id ID --query deploymentInfo.status` says `Succeeded`. `curl -s FUNCTION_URL` shows the merge commit SHA as `version`.

- [ ] **Step 2: Rollback proof**

Run `gh workflow run pipeline.yml --ref main -f inject_fault=true`.
Expected: the smoke test passes, because `/health` still works. Errors rise during the canary, the alarm fires, CodeDeploy rolls back, and the run is red. Verify that `aws lambda get-alias --name live --query FunctionVersion` is back to the previous version and `curl -s FUNCTION_URL` shows the old SHA.
Save the run URL and deployment ID.

- [ ] **Step 3: Recovery**

Wait for the alarm to clear, then push a small change to `main`. Expected: the release sets `INJECT_FAULT=false`, the canary completes, and the live version reaches 100%.

- [ ] **Step 4: Record evidence**

Save the run URLs and deployment IDs for the README in Task 12.

---

### Task 12: README, kill switch and teardown

**Files:**
- Modify: `README.md`

- [ ] **Step 1: Write the README**

Sections: what it does; a diagram (from the spec's "How it works"); a table of the gates with the proof PR links from Task 6; the rollback and clean-release run links from Task 11; the decisions (Lambda over ECS, OIDC without stored keys, pinned SHAs and the March 2026 Trivy compromise); a "Reuse" section that gives the `deliver.yml` inputs and secrets and says the deploy job only suits Lambda images.

- [ ] **Step 2: Document and test the kill switch**

Document: `aws lambda put-function-concurrency --function-name secure-delivery-demo --reserved-concurrent-executions 0`.
Test it, then undo it: run the command, confirm `curl -s -o /dev/null -w "%{http_code}" FUNCTION_URL` returns 429, then set `--reserved-concurrent-executions` to unreserved with `aws lambda delete-function-concurrency`.

- [ ] **Step 3: Document teardown**

Document `terraform -chdir=infra destroy`, which is safe because ECR uses `force_delete`. Note that the state bucket and any budget are kept on purpose, and how to remove them.

- [ ] **Step 4: Final check and commit**

Confirm `gh run list` is green on `main`, then:

```bash
git add README.md && git commit -m "docs: README with proof links, kill switch and teardown"
```

---

## Self-Review

- **Spec coverage:** goals 1 to 6 map to Tasks 4, 6, 9, 10, 11 and 7. The protection section is in Tasks 4, 5 and 7. AWS access is in Task 7. Resources are in Tasks 3, 7, 8 and 9. Release steps are in Task 10. Failure cases are in Tasks 10 and 11. Reuse is in Tasks 4 and 12. Proof is in Tasks 6 and 11. Order matches the spec.
- **Interfaces:** job names, alias `live`, function name, the `image` artifact, and the three secret names match across Tasks 4, 7, 8 and 10.
- **Open items:** the Trivy binary and action versions are confirmed at execution time (Task 4 note). The OIDC subject is read from GitHub, not written from memory (Task 7). The Python base tag is confirmed before use (Task 2).
- **Not checked:** IAM permissions are not yet tested with the policy simulator. CodeDeploy and Lambda alias behaviour is not yet tested live, and that is what Task 11 is for.
