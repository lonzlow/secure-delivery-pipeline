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


def test_production_deploys_queue_and_never_overlap():
    c = jobs()["deploy"]["concurrency"]
    assert c["group"] == "production-deploy" and c["cancel-in-progress"] is False


def test_deploy_only_runs_on_main():
    assert "refs/heads/main" in jobs()["deploy"]["if"]


def test_deploy_waits_for_the_enable_switch():
    # Without an AWS account the job is skipped, so main stays green.
    assert "vars.DEPLOY_ENABLED == 'true'" in jobs()["deploy"]["if"]
