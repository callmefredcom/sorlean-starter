"""The running gateway, checked over HTTP the way a client sees it (./test.sh starts it and runs this).

    SORLEAN_ADMIN_KEY=... python3 tests/smoke.py http://127.0.0.1:8080

The key comes from the environment and is never printed. A new route or a new action that must answer over HTTP gets
a check at the end of main()."""
import json, os, sys, urllib.error, urllib.request

BASE = sys.argv[1].rstrip("/") if len(sys.argv) > 1 else "http://127.0.0.1:8080"
KEY = os.environ.get("SORLEAN_ADMIN_KEY", "")
failed = 0


def call(method, path, body=None, key=KEY, headers=None):
    """(status, parsed JSON or text)."""
    h = dict(headers or {})
    if key:
        h["Authorization"] = f"Bearer {key}"
    data = None
    if body is not None:
        data, h["Content-Type"] = json.dumps(body).encode(), "application/json"
    try:
        with urllib.request.urlopen(urllib.request.Request(BASE + path, data=data, method=method, headers=h), timeout=30) as r:
            status, raw = r.status, r.read()
    except urllib.error.HTTPError as e:
        status, raw = e.code, e.read()
    try:
        return status, json.loads(raw)
    except ValueError:
        return status, raw.decode("utf-8", "replace")


def ok(cond, msg):
    global failed
    print(("ok  " if cond else "FAIL ") + msg, flush=True)
    failed += 0 if cond else 1


def main():
    if len(KEY) < 32:
        sys.exit("set SORLEAN_ADMIN_KEY to the administrator's API key")
    s, _ = call("GET", "/health", key=None)
    ok(s == 200, "the service answers /health")
    s, page = call("GET", "/app/", key=None)
    ok(s == 200 and "<html" in str(page).lower(), "the web client is served at /app/")
    s, me = call("GET", "/me")
    ok(s == 200, "the administrator's key signs in")
    s, _ = call("GET", "/me", key="0" * 48)
    ok(s == 401, "an unknown key is refused")

    # the add-on's schema, served by SORlean as an extension
    s, listing = call("GET", "/extensions")
    custom = next((e for e in listing.get("data", []) if e["name"] == "custom"), None) if s == 200 else None
    ok(custom is not None and "status" in [a["name"] for a in custom["actions"]], "GET /extensions lists the add-on's actions")
    s, r = call("POST", "/extensions/custom/actions/status", {})
    addons = (r.get("result") or {}).get("addons", []) if s == 200 else []
    ok(s == 200 and any(a["addon"] == "custom" and a["version"] == 1 for a in addons), "POST /extensions/custom/actions/status runs as the caller")
    s, r = call("POST", "/extensions/custom/actions/status", {}, key=None)
    ok(s == 401, "an action without a key is refused")
    s, r = call("POST", "/extensions/custom/actions/nothing_here", {})
    ok(s == 404 and r.get("code") == "no_such_action", "an unknown action answers 404 no_such_action")
    s, r = call("POST", "/extensions/custom/actions/status", {"surprise": 1})
    ok(s == 400 and r.get("code") == "unknown_field", "an unknown argument answers 400 unknown_field")
    s, r = call("POST", "/core/actions/check_invariants", {})
    ok(s == 200, "SORlean's own actions still answer beside the add-on's")

    print(f"== {failed} check(s) failed" if failed else "== the gateway answers as expected")
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
