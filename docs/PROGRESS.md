# Progress: Secure Delivery Pipeline

Last updated: 2026-12-22

## Summary

Everything that does not need AWS is finished and tested on the local branch `feat/aws-ready`. What is left needs the AWS account, or a push and merge by the owner.

## Done

- **Repo:** public at `lonzlow/secure-delivery-pipeline`. Secret scanning and push protection on. `main` requires the four gates, with force pushes and deletions blocked. The `production` environment accepts only `main`.
- **App and image:** Python handler and two-stage Docker build on Python 3.13. Trivy finds nothing, and the 27 accepted findings are gone. The 2027-01-17 deadline no longer applies.
- **Terraform:** PRs #8 and #10 combined and fixed. Four offline tests, Checkov clean with 10 reasoned skips.
- **Deploy job:** PR #9 combined and fixed. Skipped until the repository variable `DEPLOY_ENABLED` is `true`, so merging is safe now. Its steps run in tests with fake AWS commands.
- **Setup script:** `scripts/go-live.sh`, rehearsed against a local fake AWS: first run, repeat run, wrong account, URL not answering.
- **README:** going live, kill switch, teardown, reuse.
- **Proof PRs (kept open, do not merge):** #4 (unsafe Terraform) and #5 (vulnerable base image).

## Bugs found and fixed on the way

- The CodeDeploy policy ARN was wrong, so the first apply would have failed.
- Two URL permissions clashed with ones the AWS provider adds itself.
- After a rollback, the traffic loop kept running.
- A missing `FUNCTION_URL` would have let a canary pass with no traffic.
- The AWS account ID would have shown in public logs.
- `dnf update` never installed the OS fixes.

## Only provable on real AWS

IAM permissions, the canary traffic shift, the alarm and the rollback. The fake AWS does not check these.

## Open decisions for the owner

- **Push `feat/aws-ready`, open a PR and merge it.** Then close #8, #9 and #10, which it replaces.
- **Dependabot #2:** close it. It is green, but it moves Python 3.13 to 3.15 and clears only 4 of the 27 findings.
- **Dependabot #1** (trivy-action 0.36.0): leave open or close. Its image scan failed, and 0.35.0 is pinned on purpose.
- **Checkov skips to agree with:** reserved concurrency, one-year log retention, X-Ray.
- **`.env.local`:** holds Firebase settings that do not belong to this project. It is now ignored by git. Move or delete it.

## AWS status

- **Original account:** suspended. Not usable.
- **Friend's account:** not used. Should not be used.
- **Institutional organization account:** blocked. An organization service control policy denies `s3:CreateBucket`, and only that organization's admins can change it. Not usable for this project.
- **Personal account:** in progress. Owner is setting it up with a personal email and own card.
- **Local CLI profile `sdp-bootstrap`:** points at the institutional account. No longer used; the setup script uses a new profile, `sdp-personal`.
- **Access key CSV:** downloaded from the institutional account, now in `~/.aws/terrraform-bootstrap_accessKeys.csv`. Delete it. Delete that access key in the institutional account's IAM console too.

## Next steps

1. Push, open the PR, merge.
2. Finish the personal AWS account: root MFA on, paid plan with card, budget alert email chosen.
3. In Git Bash: `aws login --profile sdp-personal --region ap-southeast-2`. No IAM user or access key is needed.
4. `scripts/go-live.sh <account-id> <budget-email>`
5. First release: `gh workflow run pipeline.yml --ref main`. Expect a green deploy, and the new version at the public URL.
6. Rollback proof: `gh workflow run pipeline.yml --ref main -f inject_fault=true`. Expect a red run with the old version still live.
7. Recovery: wait for the alarm to clear, then merge a small change. Expect a green deploy.
8. Test the kill switch and undo it. Put the run links in the README where it says *pending*.
9. Delete the old `sdp-bootstrap` profile and its access key.

## Follow-up ideas (after this project)

- Serverless link shortener
- Booking system
- Business website
- AI-assisted log triage
- Upload scanner portal (phased: scan-only, then sandboxed tests, then accounts and quotas)
