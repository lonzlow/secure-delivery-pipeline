# Secure delivery pipeline: design

Date: 2026-12-16
Status: approved by owner, 2026-12-16

## Intent

A public GitHub repo with a CI/CD pipeline that tests, scans and gradually releases a container image to AWS. It is the first of five portfolio projects, and later projects ship through it.

It is mainly for recruiters hiring for cloud and DevOps roles, and secondly for freelance clients. After five minutes in the repo, a reader should believe the owner can build a delivery pipeline that stops unsafe changes and undoes a bad release without anyone stepping in.

## Goals

1. Every pull request is tested and scanned, and cannot merge if a gate fails.
2. Every merge to `main` releases by canary: 10% of traffic first, then 100%.
3. A release that causes errors is rolled back automatically.
4. The README links to real runs that prove each gate: a blocked Terraform change, a blocked image, and a rolled-back release.
5. A later project can call the same workflow from its own repo.
6. AWS costs stay under $1 a month at demo traffic.

## Non-goals

- Kubernetes, ECS, blue/green, several environments, multi-region.
- Deploying the OJT app. Its PDF conversion needs LibreOffice, which is a poor fit for Lambda.
- A shared Terraform module. Extract one when project 2 needs it.
- Dashboards, chat alerts, image signing, SBOMs.
- Running `terraform apply` from the pipeline (see "AWS access").

## Anti-goals

- A pipeline that looks secure but whose gates have never been seen to fail.
- Long-lived AWS keys anywhere in GitHub.
- A surprise AWS bill.

## Constraints

- The AWS free plan is used up, so this needs a paid account with a card.
- The repo must be public. Branch protection, environment rules and CodeQL-type features are limited on private repos under GitHub's free plan, and recruiters need to see the runs.
- Region is Sydney (`ap-southeast-2`), as in the owner's existing AWS profiles. It is one Terraform variable.

## Approaches

| | Trade-off |
|---|---|
| **A. Lambda running a container image (owner's choice)** | Costs cents a month, stays live, and project 2 is serverless too. Less typical than ECS, with a slow first request. |
| B. ECS Fargate, switched on for demos | The stronger CV keyword, but no permanent link, and about $30 a month if left running. |
| C. Kubernetes inside GitHub Actions | Free with no card, but no ECR and no real cloud deployment. |

A covers everything in the owner's brief (GitHub Actions, image build, tests, Trivy, Checkov, ECR, canary) at the lowest billing risk.

## Decided by the owner

GitHub Actions, Trivy, Checkov, ECR, canary rollout, AWS Lambda. Everything below is a proposal unless it follows directly from those.

## How it works

```
pull request or push to main
  test ------------\
  scan-infra -------+--> (pull request stops here; merge allowed if all pass)
  build -> scan-image
                    \
main only            +--> deploy: push to ECR -> publish version -> smoke test
                                  -> 10% canary for 5 min -> 100%, or rollback
```

### Repo layout

```
app/handler.py, app/test_handler.py     sample API
Dockerfile                              stages: base, test, final
infra/*.tf                              AWS resources
.github/workflows/deliver.yml           reusable workflow (workflow_call): all jobs
.github/workflows/pipeline.yml          triggers for this repo; calls deliver.yml
README.md
```

### Sample app

A small Python Lambda handler using only the standard library, on AWS's Python base image.

- `GET /` returns JSON with the app name and the running version, so the canary is visible when refreshing the page.
- `GET /health` returns 200.
- Anything else returns 404.
- When the environment variable `INJECT_FAULT` is `true`, `GET /` raises an exception and `/health` still works. This is how the rollback demo gets past the smoke test. It has to raise, because Lambda's `Errors` metric does not count a returned 500.

### Jobs

| Job | What it does | Fails when |
|---|---|---|
| `test` | `docker build --target test .` | A test fails |
| `scan-infra` | `terraform fmt -check`, `terraform validate` (no backend), Checkov on `infra/` | Any Checkov failure without a written exception |
| `build` | Builds the `final` stage for one architecture with `provenance: false`, and saves the image as a workflow artifact | The build fails |
| `scan-image` | Loads that artifact and runs Trivy | A HIGH or CRITICAL vulnerability that has a fix, or any secret found in the image |
| `deploy` | `main` only, after all four pass. Loads the same artifact and follows the release steps below | Smoke test failure, canary rollback or timeout |

Running tests as a Docker stage means a later project in any language needs no extra pipeline setup.

`provenance: false` matters because Lambda does not accept multi-architecture images, and the default attestation makes the image look like one.

**Exceptions are written down.** Checkov skips are inline comments with a reason. Trivy exceptions go in `.trivyignore.yaml` with a reason and an expiry date. Expected Checkov skips are Lambda in a VPC, a dead-letter queue, customer-managed keys, code signing and the public URL.

### Protecting the pipeline itself

In March 2026, attackers moved the version tags of Trivy's own GitHub Action to code that stole CI secrets. The design assumes a scanner can be compromised:

- Every third-party action is pinned to a full commit SHA. Dependabot proposes updates. The Trivy binary and Checkov are pinned to exact versions. Trivy 0.69.4 to 0.69.6 were malicious and must never be used (GHSA-69fq-xp46-6x23).
- Only the `deploy` job gets `id-token: write`. The scan jobs have `contents: read` and no secrets, so a bad scanner has no AWS access to steal.
- `build` uploads the image before any scanner runs, and `deploy` uses that upload. The image shipped is the one that was scanned.
- GitHub secret scanning with push protection is turned on.

### AWS access

- GitHub signs in with OIDC, so no AWS keys are stored.
- The trust policy accepts only this repo's `production` environment, which is limited to `main`. New GitHub repos put owner and repo IDs in the OIDC subject, so the exact subject is read from the repo's OIDC settings and never written from memory.
- The pipeline role can push to this one ECR repo, update and publish this one function, and run this one CodeDeploy application. It cannot change infrastructure.
- Terraform is applied by the owner from their laptop, with short-lived credentials. State is in a private, versioned, encrypted S3 bucket with S3 locking.
- The role ARN is a GitHub secret and the account ID is masked, so neither shows in public logs.

### AWS resources

ECR repo (immutable tags, keeps the last 10 images, so a few failed releases cannot push out the live one), Lambda function and `live` alias, public function URL on the alias, log group (14 days), CloudWatch alarm, CodeDeploy application and deployment group, GitHub OIDC provider, three IAM roles (pipeline, Lambda execution, CodeDeploy service), and a $5 monthly budget with email alerts.

- Terraform creates the function and alias, but ignores later changes to the image, environment, alias version and alias routing. The pipeline owns those.
- The public URL's policy needs both `lambda:InvokeFunctionUrl` and `lambda:InvokeFunction`, which AWS has required for new URLs since October 2025.
- **First-time setup:** create the state bucket, apply only the ECR repo, push a first image by hand, then apply the rest. A Lambda function cannot be created before its image exists.

### Release steps

These are inline steps in `deliver.yml`, because a separate script file would not exist in another repo that calls the workflow.

1. Push the image, tagged with the commit SHA. Skip the push if that tag already exists, so a re-run works.
2. Update the function's image, set `INJECT_FAULT` explicitly, wait for the update, and publish a version. If that version is already live, stop here and succeed, so re-running a finished release is harmless.
3. Invoke the new version directly on `/health`. Stop here if it fails. No visitor has seen it yet.
4. Start a CodeDeploy deployment with `LambdaCanary10Percent5Minutes`.
5. Send about 2 requests a second to the public URL until the deployment ends. A demo site has almost no visitors, so without this the canary would pass having tested nothing.
6. Exit with CodeDeploy's result.

The alarm fires at 3 or more errors in one minute on the `live` alias. A broken version should get about 12 errors a minute at that rate, so the alarm should fire well inside the 5 minutes. CodeDeploy then moves all traffic back.

### When things go wrong

| Case | Result |
|---|---|
| Smoke test fails | Nothing is released; the old version keeps 100% |
| Alarm fires during the canary | CodeDeploy rolls back; the run is red |
| Run is cancelled, or the traffic step fails | A cleanup step stops the deployment with rollback, so nothing is promoted untested |
| Two merges close together | Deploys queue and never overlap |
| Old version was already failing | The alarm may already be on and block the release. The README explains how to check |

### Reuse by later projects

A project calls `deliver.yml` at a pinned commit. It needs a Dockerfile with `test` and `final` stages, an `infra/` folder, and these inputs: function name, region, and the role ARN secret. ECR and CodeDeploy names match the function name.

The gates work for any container project. The deploy job only works for Lambda images, so the link shortener can use all of it. If the booking system runs elsewhere, or the website is static, those need their own deploy job.

## Cost

Checked on 2026-12-16 against AWS's Sydney price list:

| Item | Price | Expected per month |
|---|---|---|
| Lambda | 1M requests and 400,000 GB-seconds free | $0 |
| ECR | $0.10 per GB | a few cents |
| CloudWatch alarm | $0.10 each | up to $0.10 |
| CodeDeploy for Lambda | no Lambda charge in the price list | $0 |
| S3 state, logs | fractions of a cent | about $0 |

**Remaining risk:** the URL is public, so someone could flood it. The budget emails a warning but does not stop charges. The README gives one command that sets the function's concurrency to 0, which stops it at once, and the steps to destroy everything.

## Testing and proof

- Unit tests for the handler, including the fault switch.
- Three deliberate failures, kept as evidence and linked from the README:
  1. A pull request with an unsafe Terraform change, blocked by Checkov.
  2. A pull request with an old base image, blocked by Trivy.
  3. A manual run from `main` with an `inject_fault` input switched on, rolled back by the alarm. The next normal release switches it off again.
- Done when all three have failed as expected, a normal merge has reached 100%, and the live URL shows the new version.

## Order of work

1. App, tests, Dockerfile, and the gate jobs. No AWS needed.
2. Public repo, branch protection, and the first two proof pull requests.
3. AWS account, Terraform, and the first manual setup.
4. Deploy job, canary, and the rollback proof.
5. README with a diagram, links to the evidence, and the decisions.

Steps 1 and 2 already make a presentable project if AWS is delayed.

## Needed from the owner

- A paid AWS account with a card, before step 3. An expired free-plan account can be upgraded for 90 days before AWS deletes it.
- An email address for budget alerts, entered locally and never committed.
- Approval before the repo is made public.

## Left to the builder

Handler structure, Terraform file split, exact tool versions, script details, and README wording.
