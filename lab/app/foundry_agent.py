"""LAB ONLY. Creates the Foundry agent and asks it one question.

Usage: python lab/app/foundry_agent.py <azure-subscription-id> <resource-group>
Needs Azure CLI signed in, and the Foundry User role (see userObjectId in main.bicep).
"""

import json
import subprocess
import sys
import urllib.error
import urllib.request

SUBSCRIPTION, GROUP = sys.argv[1:3]
NAME = "orders-foundry-agent"


def az(*args):
    out = subprocess.run(["az", *args, "--subscription", SUBSCRIPTION, "-o", "json"], check=True, capture_output=True, text=True)
    return json.loads(out.stdout)


lab = {k: v["value"] for k, v in az("deployment", "group", "show", "-g", GROUP, "-n", "lab", "--query", "properties.outputs").items()}
token = az("account", "get-access-token", "--resource", "https://ai.azure.com")["accessToken"]


def post(path, body):
    headers = {"Authorization": f"Bearer {token}", "Content-Type": "application/json"}
    request = urllib.request.Request(f"{lab['projectEndpoint']}/{path}", json.dumps(body).encode(), headers)
    try:
        with urllib.request.urlopen(request, timeout=240) as response:
            return json.load(response)
    except urllib.error.HTTPError as error:
        raise SystemExit(f"{path}: HTTP {error.code} {error.read().decode()[:600]}") from None


agent = post(f"agents/{NAME}/versions?api-version=v1", {
    "description": "Everything through APIM: the model with the project's identity, the MCP server with the agent's own.",
    "definition": {
        "kind": "prompt",
        "model": lab["foundryModel"],
        "instructions": "Use the tools. Answer in one short sentence.",
        "tools": [{
            "type": "mcp",
            "server_label": "orders",
            "server_url": f"{lab['gatewayUrl']}/orders-mcp/mcp",
            "project_connection_id": "apim-orders-mcp",
            "require_approval": "never",
        }],
    },
})
agent_id = agent["instance_identity"]["principal_id"]
print(f"Created {NAME}, version {agent['version']}")
if lab["allowedFoundryAgentId"] != agent_id:
    raise SystemExit(f"APIM doesn't know this agent yet. Deploy main.bicep again with -p foundryAgentId={agent_id}, then run this again.")

answer = post("openai/v1/responses", {
    "input": "Get my order. What is its status and tracking code?",
    "agent_reference": {"type": "agent_reference", "name": NAME},
})
print("Steps:", [item["type"] for item in answer["output"]])
print("Answer:", "".join(part.get("text", "") for item in answer["output"] if item["type"] == "message" for part in item["content"]))
