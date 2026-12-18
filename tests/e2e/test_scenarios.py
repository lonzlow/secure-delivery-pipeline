"""Scenario tests: how the app behaves across a release, the way the canary and rollback will see it."""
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


@pytest.mark.parametrize("method,path,status", [
    ("GET", "/", 200),
    ("GET", "/health", 200),
    ("GET", "/health/", 404),      # trailing slash is a different route
    ("GET", "/HEALTH", 404),       # paths are case-sensitive
    ("POST", "/health", 404),      # only GET is served
    ("DELETE", "/", 404),
    ("GET", "/anything/else", 404),
])
def test_routing_matrix(method, path, status):
    assert handler(event(method, path), None)["statusCode"] == status


def test_every_response_is_json():
    for method, path in [("GET", "/"), ("GET", "/health"), ("GET", "/missing")]:
        r = handler(event(method, path), None)
        assert r["headers"]["content-type"] == "application/json"
        json.loads(r["body"])  # raises if not JSON


def test_canary_split_reports_each_version(monkeypatch):
    # The alias routes some requests to the new version and some to the old; each must report its own version.
    seen = {}
    for version in ["v1", "v2"]:
        monkeypatch.setenv("APP_VERSION", version)
        seen[version] = json.loads(handler(event("GET", "/"), None)["body"])["version"]
    assert seen == {"v1": "v1", "v2": "v2"}


def test_fault_on_new_version_keeps_health_green(monkeypatch):
    # The rollback alarm watches errors on "/", so /health must stay green while "/" fails.
    monkeypatch.setenv("INJECT_FAULT", "true")
    assert handler(event("GET", "/health"), None)["statusCode"] == 200
    with pytest.raises(RuntimeError):
        handler(event("GET", "/"), None)


def test_fault_switch_off_recovers_without_redeploy(monkeypatch):
    monkeypatch.setenv("INJECT_FAULT", "true")
    with pytest.raises(RuntimeError):
        handler(event("GET", "/"), None)
    monkeypatch.setenv("INJECT_FAULT", "false")
    assert handler(event("GET", "/"), None)["statusCode"] == 200


@pytest.mark.parametrize("value", ["TRUE", "1", "yes", ""])
def test_fault_only_triggers_on_exact_true(monkeypatch, value):
    # Anything but the exact string "true" must not break production by accident.
    monkeypatch.setenv("INJECT_FAULT", value)
    assert handler(event("GET", "/"), None)["statusCode"] == 200


def test_query_string_never_changes_the_route():
    assert handler(event("GET", "/", "INJECT_FAULT=true"), None)["statusCode"] == 200
