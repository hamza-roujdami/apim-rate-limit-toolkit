"""LAB ONLY. Sends bursts of calls to the lab APIM and checks which ones the policy blocks.

Usage: python lab/test.py <azure-subscription-id> <resource-group>
Needs Azure CLI signed in. Reads the lab's own test keys; never prints them.
"""

import http.client
import json
import subprocess
import sys
import time
from concurrent.futures import ThreadPoolExecutor

SUBSCRIPTION, GROUP = sys.argv[1:3]


def az(*args):
    out = subprocess.run(["az", *args, "-o", "json"], check=True, capture_output=True, text=True)
    return json.loads(out.stdout)


apim = az("apim", "list", "--subscription", SUBSCRIPTION, "-g", GROUP)[0]
gateway = apim["gatewayUrl"].removeprefix("https://")


def key(name):
    url = f"https://management.azure.com{apim['id']}/subscriptions/{name}/listSecrets?api-version=2024-05-01"
    return az("rest", "--method", "post", "--url", url)["primaryKey"]


def connect():
    """Open a connection. Retrying here is safe: no call has been sent yet, so nothing is counted."""
    for attempt in range(5):
        connection = http.client.HTTPSConnection(gateway, timeout=60)
        try:
            connection.connect()
            return connection
        except OSError:
            time.sleep(attempt + 1)
    raise SystemExit(f"Can't connect to {gateway}")


def send(connection, path, caller=None):
    connection.request("GET", f"/{path}", headers={"Ocp-Apim-Subscription-Key": KEYS[caller]} if caller else {})
    response = connection.getresponse()
    response.read()
    return response.status, response.headers


def call(path, caller=None):
    return send(connect(), path, caller)


def burst(paths, count, caller=None):
    """Send `count` calls to each path and return how many got through and how many got 429."""
    calls, workers = paths * count, 10
    with ThreadPoolExecutor(workers) as pool:
        connections = list(pool.map(lambda _: connect(), range(workers)))
        batches = pool.map(lambda i: [send(connections[i], p, caller)[0] for p in calls[i::workers]], range(workers))
        codes = [code for batch in batches for code in batch]
    return codes.count(200), codes.count(429)


KEYS = {name: key(name) for name in ("app-a", "app-b")}
SCENARIOS = [
    # name, paths, calls per path, caller, calls expected to get through
    ("Default limit applies to an unlisted API", ["reports-api/get-report"], 40, "app-a", 20),
    ("Another caller has its own counter", ["reports-api/get-report"], 40, "app-b", 20),
    ("Operation limit replaces the default", ["orders-api/list-orders"], 90, "app-a", 60),
    ("API limit is shared by its other operations", ["orders-api/get-order", "orders-api/get-invoice"], 25, "app-a", 30),
    ("Higher limit works, even if the ID uses different case", ["Chat-API/chat-completions"], 130, "app-a", 100),
    ("Exempt operation is never blocked", ["status-api/get-status"], 150, None, 150),
    ("Calls without a subscription are limited", ["open-api/get-item"], 40, None, 20),
    ("KNOWN GAP: an API without <base /> is not limited", ["nobase-api/get-item"], 40, "app-a", 40),
]

failures = 0
for name, paths, count, caller, expected in SCENARIOS:
    if time.time() % 60 > 35:  # keep each burst inside one clock minute, so the logs line up with what-if.kql
        time.sleep(62 - time.time() % 60)
    allowed, blocked = burst(paths, count, caller)
    total = count * len(paths)
    # APIM rate limiting is never exact, so allow a small difference. Unlimited calls must all pass.
    tolerance = 0 if expected == total else max(3, round(expected * 0.1))
    ok = abs(allowed - expected) <= tolerance and allowed + blocked == total
    failures += not ok
    print(f"{'PASS' if ok else 'FAIL'}  {name}: {allowed} of {total} allowed, expected about {expected}", flush=True)

status, headers = call("reports-api/get-report", "app-a")
ok = status == 429 and int(headers.get("Retry-After", 0)) > 0
failures += not ok
print(f"{'PASS' if ok else 'FAIL'}  Blocked calls get 429 with Retry-After: {status}, {headers.get('Retry-After')} s")

codes = [call("partner-api/get-item", "app-a")[0] for _ in range(5)]
ok = codes == [429] * 5
failures += not ok
print(f"{'PASS' if ok else 'FAIL'}  Backend 429s reach the caller: {codes}")

time.sleep(65)
status, headers = call("reports-api/get-report", "app-a")
ok = status == 200 and headers.get("X-RateLimit-Limit") == "20"
failures += not ok
print(f"{'PASS' if ok else 'FAIL'}  Caller works again after a minute: {status}, limit header {headers.get('X-RateLimit-Limit')}")

sys.exit(1 if failures else 0)
