"""LAB ONLY. Checks both parts of the lab: "who are you?" and "too many calls?".

Usage: python lab/test.py <azure-subscription-id> <resource-group>
It plays two external apps, app-a and app-b, with one key each. It also signs in as you, with a Microsoft Entra token.
Needs Azure CLI signed in. Reads the lab's own test keys and never prints them.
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


def entra_token():
    """A token for the lab's APIM, for the person signed in to the Azure CLI."""
    outputs = az("deployment", "group", "show", "--subscription", SUBSCRIPTION, "-g", GROUP, "-n", "lab", "--query", "properties.outputs")
    return az("account", "get-access-token", "--subscription", SUBSCRIPTION, "--resource", outputs["tokenAudience"]["value"])["accessToken"]


def sign_in(caller):
    """Headers that say who is calling: a key for an app, a token for you, nothing for anyone else."""
    if caller == "you":
        return {"Authorization": f"Bearer {TOKEN}"}
    return {"Ocp-Apim-Subscription-Key": KEYS[caller]} if caller else {}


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
    connection.request("GET", f"/{path}", headers=sign_in(caller))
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
TOKEN = entra_token()
failures = 0


def check(ok, message):
    global failures
    failures += not ok
    print(f"{'PASS' if ok else 'FAIL'}  {message}", flush=True)


print("== Who are you?")
KEYS["wrong key"] = "0" * 32
for name, method, path, caller, expected in [
    ("No key and no token", "GET", "reports-api/get-report", None, 401),
    ("Wrong key", "GET", "reports-api/get-report", "wrong key", 401),
    ("App with its own key", "GET", "orders-api/get-order", "app-a", 200),
    ("App with a valid key, on an API outside its product", "POST", "assistant-api/chat/completions", "app-a", 401),
    ("Entra token, caller on the list for this API", "GET", "reports-api/get-report", "you", 200),
    ("Entra token, caller not on the list for this API", "GET", "orders-api/get-order", "you", 403),
]:
    connection = connect()
    connection.request(method, f"/{path}", "{}" if method == "POST" else None, {**sign_in(caller), "Content-Type": "application/json"})
    status = connection.getresponse().status
    check(status == expected, f"{name}: {status}")
time.sleep(61)  # start the next part with fresh counters

print("== Too many calls?")
SCENARIOS = [
    # name, paths, calls per path, caller, calls expected to get through
    ("Default limit applies to an unlisted API", ["reports-api/get-report"], 40, "app-a", 20),
    ("Another caller has its own counter", ["reports-api/get-report"], 40, "app-b", 20),
    ("So does a caller with an Entra token", ["reports-api/get-report"], 40, "you", 20),
    ("Operation limit replaces the default", ["orders-api/list-orders"], 90, "app-a", 60),
    ("API limit is shared by its other operations", ["orders-api/get-order", "orders-api/get-invoice"], 25, "app-a", 30),
    ("Higher limit works, even if the ID uses different case", ["Chat-API/chat-completions"], 130, "app-a", 100),
    ("Exempt operation is never blocked", ["status-api/get-status"], 150, None, 150),
    ("Calls without a subscription are limited", ["open-api/get-item"], 40, None, 20),
    ("KNOWN GAP: an API without <base /> is not limited", ["nobase-api/get-item"], 40, "app-a", 40),
]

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



def post(connection, path, caller, body):
    headers = {
        **sign_in(caller),
        "Content-Type": "application/json",
        "Accept": "application/json, text/event-stream",
    }
    connection.request("POST", f"/{path}", json.dumps(body), headers)
    response = connection.getresponse()
    return response.status, response.headers, response.read().decode()


# ---- MCP servers ----
def tool_call(name, arguments):
    return {"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {"name": name, "arguments": arguments}}


connection = connect()
search = tool_call("microsoft_docs_search", {"query": "API Management rate limits"})
codes = [post(connection, "docs-mcp/mcp", "app-b", search)[0] for _ in range(14)]
check(codes.count(200) == 10 and codes.count(429) == 4, f"MCP server with its own limit of 10: {codes.count(200)} of 14 allowed")

order = tool_call("get_order", {})
codes = [post(connection, "orders-mcp/mcp", "app-b", order)[0] for _ in range(25)]
check(codes.count(200) == 20, f"MCP server built from a REST API, default limit: {codes.count(200)} of 25 allowed")
remaining = int(call("orders-api/get-order", "app-b")[1]["X-RateLimit-Remaining"])
check(remaining == 9, f"Its tool calls also count for the REST API: {30 - 1 - remaining} of 20 counted")

# ---- AI models ----
print("== Too many tokens?")
question = {"model": "lab-model", "max_tokens": 400, "messages": [{"role": "user", "content": "Write 300 words about bridges."}]}
PARALLEL = 3  # one at a time can take over a minute, and then the limit starts again


def ask(api, caller):
    try:
        return post(connect(), f"{api}/chat/completions", caller, question)
    except OSError:  # slow model answer: its tokens still count, but we can't see how many
        return None


for api, limit, caller in (("model-api", 2000, "app-b"), ("assistant-api", 5000, "you")):
    used, lost, blocked, start = 0, 0, None, time.time()
    for _ in range(6):  # 18 calls: stay below the call limit of 20
        with ThreadPoolExecutor(PARALLEL) as pool:
            replies = list(pool.map(ask, [api] * PARALLEL, [caller] * PARALLEL))
        lost += replies.count(None)
        for status, _headers, body in filter(None, replies):
            if status == 200:
                used += json.loads(body)["usage"]["total_tokens"]
            else:
                blocked = status, json.loads(body).get("message", "")
        if blocked:
            break
    # Calls already on their way when the limit is crossed are still answered, so usage ends above it.
    ok = blocked is not None and blocked[0] == 429 and "Token limit" in blocked[1] and limit - 450 * lost <= used <= limit + 450 * PARALLEL
    check(ok, f"Token limit of {limit} on {api}: blocked after {used} tokens in {time.time() - start:.0f} s")

sys.exit(1 if failures else 0)
