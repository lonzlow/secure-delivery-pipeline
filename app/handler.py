import json
import os


def _respond(status, payload):
    return {
        "statusCode": status,
        "headers": {"content-type": "application/json"},
        "body": json.dumps(payload),
    }


def handler(event, context):
    # Read per request, not at import, so the fault switch and version can change without a redeploy.
    method = event["requestContext"]["http"]["method"]
    path = event["rawPath"]  # Function URLs send the query string separately, so it never reaches here.

    if method == "GET" and path == "/":
        if os.environ.get("INJECT_FAULT") == "true":
            # Must raise: Lambda's Errors metric does not count a returned 500, and the rollback alarm needs it.
            raise RuntimeError("injected fault")
        return _respond(200, {"app": "secure-delivery-demo", "version": os.environ.get("APP_VERSION", "unknown")})
    if method == "GET" and path == "/health":
        return _respond(200, {"status": "ok"})
    return _respond(404, {"error": "not found"})
