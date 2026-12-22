# APIM Rate Limit Toolkit

Set rate limits in Azure API Management (APIM) without blocking real applications by mistake.

> Community project. Not an official Microsoft product. Always test outside production first.

It covers the three kinds of backend you usually find behind APIM:

| Backend | What to limit | Check first | Apply |
|---|---|---|---|
| **REST APIs** | Calls | [`what-if.kql`](queries/what-if.kql) | [`rate-limits.xml`](policies/rate-limits.xml) |
| **MCP servers** | Calls (every MCP message counts) | [`what-if.kql`](queries/what-if.kql) | [`rate-limits.xml`](policies/rate-limits.xml) |
| **AI models** | Calls **and tokens** | [`what-if.kql`](queries/what-if.kql) and [`what-if-tokens.kql`](queries/what-if-tokens.kql) | [`rate-limits.xml`](policies/rate-limits.xml) and [`token-limits.xml`](policies/token-limits.xml) |

Then use [`watch-429.kql`](queries/watch-429.kql) to see who is being blocked, for all three.

There is nothing to install. The queries are read-only and run in your own Log Analytics workspace.

```
 1. CHECK                2. APPLY                     3. WATCH
 what-if.kql      ──►    rate-limits.xml       ──►    watch-429.kql
 which calls would       one default limit,           who is blocked,
 be blocked?             plus exceptions              and by what?
       ▲                                                   │
       └──────────────── adjust the limits ◄───────────────┘
```

## Before you start

- APIM gateway logs must go to Log Analytics, in **resource-specific** tables ([how to](https://learn.microsoft.com/azure/api-management/monitor-api-management)).
- You need read access to that workspace, and permission to edit policies in APIM.
- The Consumption tier isn't supported, because it doesn't have `rate-limit-by-key`.

## Step 1: Check your limits against past traffic

1. In the Azure portal, open your APIM instance and select **Monitoring > Logs**.
2. Paste [`what-if.kql`](queries/what-if.kql).
3. Edit the block marked `EDIT HERE`: your APIM name, the default limit and your exceptions.
4. Run it, and adjust the limits until you're happy with the result. If it's slow, start with `7d`.

Example result, with made-up data and a default limit of 20 (some columns left out):

| Result | Rule | Source | Caller | Limit | PeakPerMinute | BlockedPercent |
|---|---|---|---|---|---|---|
| Would block calls | catalog-api | Default | web-shop | 20 | 75 | 41.3 |
| Fix errors first | billing-api | Default | no-subscription | 20 | 4 | 0 |
| OK | orders-api/list-orders | Operation | mobile-app | 60 | 41 | 0 |

- **Would block calls:** raise the limit, or confirm that this traffic should be blocked.
- **Fix errors first:** at least half of the calls fail. Fix the cause before choosing a limit.
- **Source = Default:** you haven't listed this API, so it gets the default limit.

A common starting point is 20 to 30% above the normal peak. Check that your backend can handle it too.

## Step 2: Apply the limits

1. In APIM, go to **APIs > Policy fragments > Create**. Name it `rate-limits`.
2. Paste [`rate-limits.xml`](policies/rate-limits.xml) and enter the same limits in its `EDIT HERE` block.
3. Go to **APIs > All APIs** and open the policy editor. **Save a copy of the current policy.**
4. Add this one line inside `<inbound>`. Keep everything else as it is, and don't add `<base />` (APIM doesn't allow it at this level):

   ```xml
   <include-fragment fragment-id="rate-limits" />
   ```

**To undo it,** remove that line and save.

How it chooses a limit: operation first, then API, then the default. Only one limit from this fragment applies to each call.
Rate limits you already have in other policies still apply too.

## Step 3: Watch for blocked calls

Run [`watch-429.kql`](queries/watch-429.kql). It separates calls blocked by a rate limit, a token limit or the backend.
To be notified, use it in an [Azure Monitor alert](https://learn.microsoft.com/azure/azure-monitor/alerts/alerts-create-log-alert-rule).

## MCP servers

The steps above already cover MCP servers. Three things are different:

- **Every message counts, not only tool calls.** In our test, connecting and listing the tools used 3 calls before any tool ran. Don't set the limit too low.
- **A tool built from a REST API counts twice:** once for the MCP server and once for the REST API. Check both limits.
- **If the REST API behind a tool is blocked, the agent may not notice.** In our test it got a normal answer (HTTP 200) with the 429 message as text. Keep the MCP server's limit below the REST API's limit, so the agent gets a clear 429.

Use the **API ID** of the MCP server in the limits list, such as `docs-mcp`. This is simpler than the operation ID, which depends on the type of server (`postMcp` or `passThroughMcp` in our logs).

## AI models

Limit calls as above, then add a token limit, because one call can use 50 tokens or 50,000.

1. **Turn on token logs.** In APIM, go to **Monitoring > Diagnostic settings** and select **Logs related to generative AI gateway**. Then open the model API's **Settings > Diagnostic Logs > Azure Monitor** and enable **Log LLM messages**. Leave **Log prompts** and **Log completions** off, because they can contain sensitive data ([how to](https://learn.microsoft.com/azure/api-management/api-management-howto-llm-logs)).
2. **Check.** After a few days of normal traffic, run [`what-if-tokens.kql`](queries/what-if-tokens.kql) with your proposed limits. Do this before you apply them: blocked calls use no tokens, so they don't show up later.
3. **Apply.** Create a policy fragment named `token-limits` from [`token-limits.xml`](policies/token-limits.xml). In **each model API**, add this line inside `<inbound>`, after `<base />`:

   ```xml
   <include-fragment fragment-id="token-limits" />
   ```

- **It works with** OpenAI Chat Completions and Responses, Google Vertex AI, and Anthropic Messages (v2 tiers only). We tested Chat Completions.
- **Usage can go a little over the limit.** APIM only knows the tokens after the answer, so the call that crosses the limit still gets through. Many calls at the same time can go further over.

## Good to know

- **Limits are per caller.** A caller is an APIM subscription. Apps that share a subscription share its limit.
- **Calls without a subscription share one counter per rule,** so one busy app can block the others. Give each app its own subscription where you can.
- **APIs without `<base />` in their inbound policy skip this fragment.** The what-if query can't see this, so check those APIs one by one.
- **Why not the simpler `rate-limit` policy?** APIM doesn't allow it at All APIs level, and it ignores calls without a subscription. Its limits also add up: in our test, a default of 20 blocked an API that had its own limit of 800.
- **Rate limiting is never exact,** and the queries are estimates. They check every 60-second window in 10-second steps.
- **Several regions or gateways?** Each one counts separately.
- **Your exports may contain sensitive data.** Don't commit query results to Git.

## What has been tested

Tested in December 2026 on a **classic Developer** instance with made-up APIs, a Foundry model (`gpt-4.1-mini`) and two MCP servers. **Not tested on the v2 tiers**, which [count calls differently](https://learn.microsoft.com/azure/api-management/api-management-sample-flexible-throttling), so test again there.

| Type | Test | Limit | Sent | Allowed |
|---|---|---|---|---|
| REST | API that isn't listed (default) | 20 | 40 | 20 |
| REST | Same API, another caller | 20 | 40 | 20 |
| REST | Operation with its own limit | 60 | 90 | 60 |
| REST | API limit shared by two operations | 30 | 50 | 30 |
| REST | Higher limit, ID typed in different case | 100 | 130 | 100 |
| REST | Exempt operation | none | 150 | 150 |
| REST | Calls without a subscription | 20 | 40 | 20 |
| REST | API without `<base />` (known gap) | not applied | 40 | 40 |
| MCP | External MCP server with its own limit | 10 | 14 | 10 |
| MCP | MCP server built from a REST API (default) | 20 | 25 | 20 |
| AI | Model with its own token limit | 2,000 tokens | until blocked | 2,270 tokens |
| AI | Model with the default token limit | 5,000 tokens | until blocked | 5,305 tokens |

For the REST and MCP tests where the limits applied, `what-if.kql` estimated the number of blocked calls exactly. The tests send short bursts. Real traffic is less regular, so expect differences.

You can repeat the tests in your own **lab** subscription. This creates resources that cost money:

```bash
az group create -n rg-apim-ratelimit-lab -l uaenorth
az deployment group create -g rg-apim-ratelimit-lab -n lab -f lab/main.bicep
python lab/test.py <azure-subscription-id> rg-apim-ratelimit-lab
az group delete -n rg-apim-ratelimit-lab      # when you're done
```

## Microsoft documentation

- [rate-limit-by-key policy](https://learn.microsoft.com/azure/api-management/rate-limit-by-key-policy)
- [llm-token-limit policy](https://learn.microsoft.com/azure/api-management/llm-token-limit-policy)
- [MCP servers in APIM](https://learn.microsoft.com/azure/api-management/mcp-server-overview)
- [Policy fragments](https://learn.microsoft.com/azure/api-management/policy-fragments)
- [Request throttling in APIM](https://learn.microsoft.com/azure/api-management/api-management-sample-flexible-throttling)

## License

[MIT](LICENSE)
