"""Runs the deploy job's shell steps the way GitHub Actions does, with fake aws, docker and curl commands."""
import json
import os
import shutil
import subprocess
import time
from pathlib import Path

import pytest
import yaml

pytestmark = pytest.mark.skipif(
    os.name == "nt" or not shutil.which("jq"),
    reason="needs Linux and jq; the Docker test stage has both",
)

SHA = "a" * 40

FAKE_AWS = r"""#!/bin/bash
echo "aws $*" >> "$CALLS"
case "$1 $2" in
  "ecr get-login-password") echo password ;;
  "ecr describe-images") exit "$IMAGE_MISSING" ;;
  "lambda get-function-configuration") echo "{\"APP_VERSION\":\"$LIVE_SHA\",\"INJECT_FAULT\":\"false\"}" ;;
  "lambda publish-version") echo 2 ;;
  "lambda get-alias") echo 1 ;;
  "lambda invoke") echo "{\"statusCode\": $SMOKE_STATUS}" > out.json ;;
  "deploy create-deployment") echo d-TEST ;;
  "deploy wait") sleep 1; exit "$CANARY_EXIT" ;;
  "deploy get-deployment") echo "$DEPLOY_STATUS" ;;
esac
"""
FAKE_OTHER = '#!/bin/bash\necho "$(basename "$0") $*" >> "$CALLS"\n'


def run_deploy(tmp_path, **scenario):
    """Run the steps in order. Returns the name of the step that failed (or None) and every command called."""
    job = yaml.safe_load(Path(".github/workflows/deliver.yml").read_text())["jobs"]["deploy"]
    bin_dir = tmp_path / "bin"
    bin_dir.mkdir()
    for name, body in {"aws": FAKE_AWS, "docker": FAKE_OTHER, "curl": FAKE_OTHER}.items():
        (bin_dir / name).write_text(body)
        (bin_dir / name).chmod(0o755)
    calls, gh_env, gh_out = (tmp_path / n for n in ("calls", "env", "output"))
    for f in (calls, gh_env, gh_out):
        f.touch()

    env = {
        "PATH": f"{bin_dir}:{os.environ['PATH']}", "CALLS": str(calls),
        "GITHUB_ENV": str(gh_env), "GITHUB_OUTPUT": str(gh_out),
        "FN": "secure-delivery-demo", "REGION": "ap-southeast-2", "SHA": SHA, "FAULT": "false",
        "ROLE_ARN": "arn:aws:iam::123456789012:role/pipeline",
        "ECR_URL": "123456789012.dkr.ecr.ap-southeast-2.amazonaws.com/secure-delivery-demo",
        "FUNCTION_URL": "https://demo.example/",
        "IMAGE_MISSING": "1", "LIVE_SHA": "old", "SMOKE_STATUS": "200", "CANARY_EXIT": "0", "DEPLOY_STATUS": "Stopped",
        **scenario,
    }
    failed = None
    for step in job["steps"]:
        if "run" not in step:
            continue
        condition = str(step.get("if", ""))
        if "failure()" in condition:
            if not failed:
                continue
        elif failed or ("done == 'false'" in condition and "done=true" in gh_out.read_text()):
            continue
        for line in gh_env.read_text().splitlines():
            key, value = line.split("=", 1)
            env[key] = value
        # GitHub's default shell is "bash -e", so a failing command ends the step at once.
        result = subprocess.run(["bash", "-e", "-c", step["run"]], env=env, cwd=tmp_path,
                                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=30)
        if result.returncode and not failed:
            failed = step["name"]
    return failed, calls


def position(calls, text):
    return next(i for i, line in enumerate(calls.read_text().splitlines()) if text in line)


def test_clean_release(tmp_path):
    failed, calls = run_deploy(tmp_path)
    assert failed is None
    order = ["docker push", "update-function-code", "publish-version", "wait published-version-active",
             "lambda invoke", "create-deployment", "wait deployment-successful"]
    positions = [position(calls, text) for text in order]
    assert positions == sorted(positions)
    assert "curl" in calls.read_text()
    assert "stop-deployment" not in calls.read_text()
    appspec = json.loads((tmp_path / "revision.json").read_text())["appSpecContent"]["content"]
    assert '"version":0.0' in appspec
    assert json.loads(appspec)["Resources"][0]["app"]["Properties"] == {
        "Name": "secure-delivery-demo", "Alias": "live", "CurrentVersion": "1", "TargetVersion": "2"}


def test_image_already_pushed_is_not_pushed_again(tmp_path):
    failed, calls = run_deploy(tmp_path, IMAGE_MISSING="0")
    assert failed is None and "docker push" not in calls.read_text()


def test_already_live_publishes_nothing(tmp_path):
    failed, calls = run_deploy(tmp_path, LIVE_SHA=SHA)
    assert failed is None and "publish-version" not in calls.read_text()


def test_failed_smoke_test_releases_nothing(tmp_path):
    failed, calls = run_deploy(tmp_path, SMOKE_STATUS="500")
    assert failed.startswith("Smoke test")
    assert "create-deployment" not in calls.read_text()


def test_rollback_fails_the_run_and_stops_traffic(tmp_path):
    failed, calls = run_deploy(tmp_path, CANARY_EXIT="255")
    assert failed.startswith("Send traffic")
    assert "stop-deployment" not in calls.read_text()  # CodeDeploy has already stopped it
    after = calls.read_text().count("curl")
    time.sleep(1.5)
    assert calls.read_text().count("curl") == after, "traffic loop is still running"


def test_interrupted_canary_is_stopped(tmp_path):
    failed, calls = run_deploy(tmp_path, CANARY_EXIT="255", DEPLOY_STATUS="InProgress")
    assert failed.startswith("Send traffic")
    assert "stop-deployment" in calls.read_text()


@pytest.mark.parametrize("setting", ["ROLE_ARN", "ECR_URL", "FUNCTION_URL"])
def test_missing_setting_fails_before_touching_aws(tmp_path, setting):
    # A canary with no traffic would pass without testing anything.
    failed, calls = run_deploy(tmp_path, **{setting: ""})
    assert failed and calls.read_text() == ""
