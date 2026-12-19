"""Container scenarios: run the built final image the way Lambda does. Needs Docker; set E2E_DOCKER=1 to run."""
import json
import os
import shutil
import subprocess
import time
import urllib.request
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[2]
IMAGE = "secure-delivery-e2e:local"
NAME = "sdp-e2e"

pytestmark = pytest.mark.skipif(
    os.environ.get("E2E_DOCKER") != "1" or shutil.which("docker") is None,
    reason="set E2E_DOCKER=1 with Docker running to run container scenarios",
)


def docker(*args, **kw):
    return subprocess.run(["docker", *args], check=True, capture_output=True, text=True, **kw)


@pytest.fixture(scope="module", autouse=True)
def image():
    docker("build", "--target", "final", "-t", IMAGE, str(ROOT))
    yield IMAGE


def run_container(*env_pairs):
    args = ["run", "--rm", "-d", "--name", NAME, "-p", "9100:8080"]
    for pair in env_pairs:
        args += ["-e", pair]
    docker(*args, IMAGE)
    time.sleep(3)


def stop_container():
    subprocess.run(["docker", "stop", NAME], capture_output=True)


def invoke(method="GET", path="/"):
    body = json.dumps({"rawPath": path, "rawQueryString": "",
                       "requestContext": {"http": {"method": method}}}).encode()
    req = urllib.request.Request("http://localhost:9100/2015-03-31/functions/function/invocations",
                                 data=body, method="POST")
    with urllib.request.urlopen(req, timeout=20) as resp:
        return json.loads(resp.read())


def test_root_returns_version_from_env():
    run_container("APP_VERSION=7")
    try:
        result = invoke("GET", "/")
        assert result["statusCode"] == 200
        assert json.loads(result["body"]) == {"app": "secure-delivery-demo", "version": "7"}
    finally:
        stop_container()


def test_injected_fault_surfaces_as_lambda_error():
    run_container("INJECT_FAULT=true")
    try:
        result = invoke("GET", "/")
        # Lambda reports a raised exception as errorMessage, not as a 500 statusCode.
        assert "injected fault" in result.get("errorMessage", "")
        assert "statusCode" not in result
    finally:
        stop_container()


def test_health_route_works_in_container():
    run_container()
    try:
        assert invoke("GET", "/health")["statusCode"] == 200
        assert invoke("GET", "/nope")["statusCode"] == 404
    finally:
        stop_container()


def test_final_image_has_no_dev_tools():
    out = docker("run", "--rm", "--entrypoint", "/bin/sh", IMAGE, "-c",
                 "python -c 'import pytest' 2>&1; echo done").stdout
    assert "ModuleNotFoundError" in out
