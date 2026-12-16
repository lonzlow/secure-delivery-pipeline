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
