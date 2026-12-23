"""LAB ONLY. Agent Framework agent on Container Apps. Everything it uses goes through APIM:
a model, an MCP server and a REST API. It signs in with its managed identity, so there are no keys.
"""

import asyncio
import os

import httpx2
from agent_framework import Agent, MCPStreamableHTTPTool, tool
from agent_framework.openai import OpenAIChatCompletionClient
from azure.identity import ManagedIdentityCredential

APIM = os.environ["APIM_URL"]
QUESTION = "Get my order and today's report. What is the order status, and how many orders are late?"
credential = ManagedIdentityCredential()


def token():
    return credential.get_token("https://cognitiveservices.azure.com/.default").token


async def model_token():  # the model client needs an async function
    return token()


class ManagedIdentityAuth(httpx2.Auth):
    """Adds a fresh token to every call."""

    def auth_flow(self, request):
        request.headers["Authorization"] = f"Bearer {token()}"
        yield request


async def ask():
    async with httpx2.AsyncClient(auth=ManagedIdentityAuth(), timeout=60) as http:

        @tool(approval_mode="never_require")
        async def get_report() -> str:
            """Get today's orders report."""
            response = await http.get(f"{APIM}/reports-api/get-report")
            response.raise_for_status()
            return response.text

        model = OpenAIChatCompletionClient(model=os.environ["MODEL"], base_url=f"{APIM}/model-api", api_key=model_token)
        async with MCPStreamableHTTPTool(
            name="orders", url=f"{APIM}/orders-mcp/mcp", http_client=http, load_prompts=False, approval_mode="never_require"
        ) as orders:
            agent = Agent(
                client=model,
                name="orders-agent",
                instructions="Use the tools. Answer in one short sentence.",
                tools=[orders, get_report],
            )
            return (await agent.run(QUESTION)).text


async def main():
    while True:
        try:
            print("answer:", await ask(), flush=True)
        except Exception as error:  # keep running, and show why in the logs
            print("error:", type(error).__name__, str(error)[:400], flush=True)
        await asyncio.sleep(int(os.environ["INTERVAL_SECONDS"]))


asyncio.run(main())
