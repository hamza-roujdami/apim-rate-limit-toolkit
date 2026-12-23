# APIM Rate Limit Toolkit

> Community project. Not an official Microsoft product. Always test outside production first.

**Set rate limits in Azure API Management (APIM) without blocking real applications by mistake.**

A rate limit protects your backends from too many calls: a busy app, a script with a bug, or an AI agent stuck in a loop. But if the limit is too low, you block the people and applications that depend on you. It's hard to know the right number before you try it.

This toolkit helps you choose with your own data:

1. **Check:** see which of your past calls a limit would have blocked, before you apply anything.
2. **Apply:** use one policy with a default limit, plus exceptions for the APIs that need more or less.
3. **Watch:** see who is being blocked, and why.

It works for **REST APIs, MCP servers and AI models**, and there is nothing to install.

## Contents

**[Part 1: Use it in your environment](#part-1-use-it-in-your-environment)**: check, apply and watch limits on your own APIM. Nothing changes until you apply a policy yourself in step 2.

- [Before you start](#before-you-start)
- [Step 1: Check your limits against past traffic](#step-1-check-your-limits-against-past-traffic)
- [Step 2: Apply the limits](#step-2-apply-the-limits)
- [Step 3: Watch for blocked calls](#step-3-watch-for-blocked-calls)
- [MCP servers](#mcp-servers)
- [AI models](#ai-models)
- [Good to know](#good-to-know)

**[Part 2: Try it in a lab](#part-2-try-it-in-a-lab)** (optional): see APIM check who is calling, then limit how much they call. It uses made-up APIs, AI models and agents, in a new resource group. You don't need it to use Part 1.

- [What the lab looks like](#what-the-lab-looks-like)
- [Who are you?](#who-are-you)
- [Too many calls?](#too-many-calls)
- [Run it](#run-it)
- [What we tested, and the results](#what-we-tested-and-the-results)

[Microsoft documentation](#microsoft-documentation) · [License](#license)

---

# Part 1: Use it in your environment

You need the files in [`queries`](queries) and [`policies`](policies). The queries are read-only and run in your own Log Analytics workspace.

```
 1. CHECK                2. APPLY                     3. WATCH
 what-if.kql      ──►    rate-limits.xml       ──►    watch-429.kql
 which calls would       one default limit,           who is blocked,
 be blocked?             plus exceptions              and by what?
       ▲                                                   │
       └──────────────── adjust the limits ◄───────────────┘
```

It covers the three kinds of backend you usually find behind APIM:

| Backend | What to limit | Check first | Apply |
|---|---|---|---|
| **REST APIs** | Calls | [`what-if.kql`](queries/what-if.kql) | [`rate-limits.xml`](policies/rate-limits.xml) |
| **MCP servers** | Calls (every MCP message counts) | [`what-if.kql`](queries/what-if.kql) | [`rate-limits.xml`](policies/rate-limits.xml) |
| **AI models** | Calls **and tokens** | [`what-if.kql`](queries/what-if.kql) and [`what-if-tokens.kql`](queries/what-if-tokens.kql) | [`rate-limits.xml`](policies/rate-limits.xml) and [`token-limits.xml`](policies/token-limits.xml) |

### Before you start

- APIM gateway logs must go to Log Analytics, in **resource-specific** tables ([how to](https://learn.microsoft.com/azure/api-management/monitor-api-management)).
- You need read access to that workspace, and permission to edit policies in APIM.
- The Consumption tier isn't supported, because it doesn't have `rate-limit-by-key`.

### Step 1: Check your limits against past traffic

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

### Step 2: Apply the limits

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

### Step 3: Watch for blocked calls

Run [`watch-429.kql`](queries/watch-429.kql). It separates calls blocked by a rate limit, a token limit or the backend.
To be notified, use it in an [Azure Monitor alert](https://learn.microsoft.com/azure/azure-monitor/alerts/alerts-create-log-alert-rule).

### MCP servers

The steps above already cover MCP servers. Three things are different:

- **Every message counts, not only tool calls.** In our test, connecting and listing the tools used 3 calls before any tool ran. Don't set the limit too low.
- **A tool built from a REST API counts twice:** once for the MCP server and once for the REST API. Check both limits.
- **If the REST API behind a tool is blocked, the agent may not notice.** In our test it got a normal answer (HTTP 200) with the 429 message as text. Keep the MCP server's limit below the REST API's limit, so the agent gets a clear 429.

Use the **API ID** of the MCP server in the limits list, such as `docs-mcp`. This is simpler than the operation ID, which depends on the type of server (`postMcp` or `passThroughMcp` in our logs).

### AI models

Limit calls as above, then add a token limit, because one call can use 50 tokens or 50,000.

1. **Turn on token logs.** In APIM, go to **Monitoring > Diagnostic settings** and select **Logs related to generative AI gateway**. Then open the model API's **Settings > Diagnostic Logs > Azure Monitor** and enable **Log LLM messages**. Leave **Log prompts** and **Log completions** off, because they can contain sensitive data ([how to](https://learn.microsoft.com/azure/api-management/api-management-howto-llm-logs)).
2. **Check.** After a few days of normal traffic, run [`what-if-tokens.kql`](queries/what-if-tokens.kql) with your proposed limits. Do this before you apply them: blocked calls use no tokens, so they don't show up later.
3. **Apply.** Create a policy fragment named `token-limits` from [`token-limits.xml`](policies/token-limits.xml). In **each model API**, add this line inside `<inbound>`, after `<base />`:

   ```xml
   <include-fragment fragment-id="token-limits" />
   ```

- **It works with** OpenAI Chat Completions and Responses, Google Vertex AI, and Anthropic Messages (v2 tiers only). We tested Chat Completions.
- **Usage can go a little over the limit.** APIM only knows the tokens after the answer, so the call that crosses the limit still gets through. Many calls at the same time can go further over.

### Good to know

- **Limits are per caller.** A caller is an APIM subscription. Apps that share a subscription share its limit.
- **Calls without a subscription share one counter per rule,** so one busy app can block the others. Give each app its own subscription where you can.
- **Agents that sign in with Microsoft Entra and no subscription** can still get their own counter. Check the token in the API's inbound policy, before `<base />`, and put the caller's ID in the variable `rl-caller`. For an example, see [`sign-in.xml`](lab/sign-in.xml). Only use an ID from a token you have validated. The queries can't tell these callers apart: they show them together as `no-subscription`, so `what-if.kql` may estimate too many blocked calls.
- **APIs without `<base />` in their inbound policy skip this fragment.** The what-if query can't see this, so check those APIs one by one.
- **Why not the simpler `rate-limit` policy?** APIM doesn't allow it at All APIs level, and it ignores calls without a subscription. Its limits also add up: in our test, a default of 20 blocked an API that had its own limit of 800.
- **Rate limiting is never exact,** and the queries are estimates. They check every 60-second window in 10-second steps.
- **APIM passes the caller's subscription key on to the backend by default.** If the backend shouldn't see it, remove the header at the end of `<inbound>` ([how to](https://learn.microsoft.com/azure/api-management/api-management-subscriptions#use-a-subscription-key)).
- **Several regions or gateways?** Each one counts separately.
- **Your exports may contain sensitive data.** Don't commit query results to Git.

---

# Part 2: Try it in a lab

The lab is a small, separate example of a typical setup. It shows the two questions APIM asks for every call:

1. **Who are you?** APIM checks the caller, and which APIs it may use.
2. **Too many calls?** APIM counts the calls of each caller, and blocks those over the limit.

The order matters: APIM can only give each caller its own limit if it knows who is calling. Everything is in [`lab`](lab), and it uses the same limit policies as Part 1.

### What the lab looks like

```
 CONSUMERS                    APIM                              BACKENDS
 who calls                    the front door                    who answers

 app-a, app-b ────────┐    ┌──────────────────────────┐    ┌──► REST APIs
 external apps        │    │ 1. Who are you?          │    │    orders-api, reports-api
 (one key each)       │    │    key or Entra token    │    │    (made-up answers)
                      │    │    May you call this API?│    │
 agent.py ────────────┤    │                          │    ├──► MCP servers
 on Container Apps    ├───►│ 2. Too many calls?       ├───►│    orders-mcp (from orders-api)
 (Entra token)        │    │    ◄── RATE LIMIT        │    │    docs-mcp (Microsoft Learn)
                      │    │    Too many tokens?      │    │
 Foundry agent ───────┘    │    ◄── TOKEN LIMIT       │    └──► AI models in Foundry
 in Microsoft Foundry      │    (AI models only)      │         gpt-4.1-mini
 (Entra token)             │                          │         gpt-5.4-mini
                           │ 3. Forward the call      │
                           └────────────┬─────────────┘
                                        │
                                        ▼
                           Not allowed? 401 or 403
                           Over the limit? 429
                           The backend is never called
```

### Who are you?

| Consumer | How it signs in | What it may call |
|---|---|---|
| `app-a` and `app-b`: external apps that can't use Microsoft Entra, played by [`test.py`](lab/test.py) | Its own subscription key | The APIs in the product `external-apps` |
| [`agent.py`](lab/agent.py): Microsoft Agent Framework, asks a question every 5 minutes | Token from its managed identity | `model-api`, `orders-mcp`, `reports-api` |
| Foundry agent, created by [`foundry_agent.py`](lab/foundry_agent.py) | Model: token from the project's managed identity. MCP: token from the agent's own identity | `assistant-api`, `orders-mcp` |

The good practices behind it:

- **One identity or key per app, never shared.** Otherwise APIM can't tell the apps apart.
- **Entra tokens where possible, keys where not.** A key alone is [not a strong form of authentication](https://learn.microsoft.com/azure/api-management/authentication-authorization-overview#client-side-options), so keep it for apps that can't do better, store it safely and change it regularly.
- **Only the APIs they need.** A key opens one product, not all APIs. For tokens, [`sign-in.xml`](lab/sign-in.xml) has one list of who may call what.
- **Tokens made for this APIM only.** The lab has its own Entra app, so a token for another service is refused.
- **APIM signs in to the AI models itself,** with its managed identity. Apps never get a model key, and APIM doesn't pass their own key on to the models or to `docs-mcp`.

Keys and tokens work side by side because every one of these APIs requires a key. Calls without a key go to a second product, `agents`, whose policy checks the token.

### Too many calls?

These are the two policies from Part 1. Each caller has its own counter, whether it uses a key or a token.

| Limit | Policy | Example in the lab |
|---|---|---|
| Calls per minute | [`rate-limits.xml`](policies/rate-limits.xml) | 20 by default, 30 for `orders-api`, 10 for `docs-mcp` |
| Tokens per minute (AI models) | [`token-limits.xml`](policies/token-limits.xml) | 5,000 by default, 2,000 for `model-api` |

### Run it

You need the Azure CLI, Python 3, and permission to create resources, **role assignments** and an **Entra app** in a **non-production** environment, with quota for the two models. A new APIM instance usually takes 30 minutes or more. **The lab costs money until you delete it.**

> The parts of this lab are tested, but we built it in stages. Creating all of it at once in an empty resource group isn't tested yet.

**1. Create the lab** in a new resource group:

```bash
SUB=<azure-subscription-id>
RG=rg-apim-ratelimit-lab
ME=$(az ad signed-in-user show --query id -o tsv)

az group create --subscription $SUB -n $RG -l uaenorth
az deployment group create --subscription $SUB -g $RG -n lab -f lab/main.bicep -p userObjectId=$ME
```

**2. Test it.** This runs 23 checks: who are you, too many calls, and too many tokens. It plays the two external apps, and also signs in as you to test Entra tokens:

```bash
python3 lab/test.py $SUB $RG
```

**3. Add the Foundry agent.** The first run creates it and prints its ID. Deploy again with that ID so that APIM accepts the agent, then run the script again:

```bash
python3 lab/foundry_agent.py $SUB $RG
az deployment group create --subscription $SUB -g $RG -n lab -f lab/main.bicep -p userObjectId=$ME foundryAgentId=<id-from-the-script>
python3 lab/foundry_agent.py $SUB $RG
```

**4. See the results in the logs.** Run the queries from Part 1 with the lab's APIM name. The first logs of a new workspace can take about 30 minutes.

**5. Delete everything** when you're done. The Entra app isn't in the resource group, so delete it too:

```bash
APP=$(az deployment group show --subscription $SUB -g $RG -n lab --query properties.outputs.entraAppId.value -o tsv)
az ad app delete --id $APP
az group delete --subscription $SUB -n $RG
```

To create the lab again soon after, use another resource group name. Azure keeps the names of deleted APIM and Foundry resources for a while.

### What we tested, and the results

Tested in December 2026 on a **classic Developer** instance with made-up APIs, two Foundry models (the limits with `gpt-4.1-mini`, the Foundry agent with `gpt-5.4-mini`) and two MCP servers. **Not tested on the v2 tiers**, which [count calls differently](https://learn.microsoft.com/azure/api-management/api-management-sample-flexible-throttling), so test again there.

**Who are you?**

| Call | Answer |
|---|---|
| No key and no token | 401 |
| Wrong key | 401 |
| App with its own key | 200 |
| App with a valid key, on an API outside its product | 401 |
| Entra token, caller on the list for this API | 200 |
| Entra token, caller not on the list for this API | 403 |

**Too many calls?**

| Type | Test | Limit | Sent | Allowed |
|---|---|---|---|---|
| REST | API that isn't listed (default) | 20 | 40 | 20 |
| REST | Same API, another caller | 20 | 40 | 20 |
| REST | Same API, a caller with an Entra token | 20 | 40 | 20 |
| REST | Operation with its own limit | 60 | 90 | 60 |
| REST | API limit shared by two operations | 30 | 50 | 30 |
| REST | Higher limit, ID typed in different case | 100 | 130 | 100 |
| REST | Exempt operation | none | 150 | 150 |
| REST | Calls without a subscription | 20 | 40 | 20 |
| REST | API without `<base />` (known gap) | not applied | 40 | 40 |
| MCP | External MCP server with its own limit | 10 | 14 | 10 |
| MCP | MCP server built from a REST API (default) | 20 | 25 | 20 |
| AI | Model with its own token limit | 2,000 tokens | until blocked | 2,252 tokens |
| AI | Model with the default token limit | 5,000 tokens | until blocked | 5,739 tokens |

For the REST and MCP tests where the limits applied, `what-if.kql` estimated the number of blocked calls exactly, or within one call. The tests send short bursts. Real traffic is less regular, so expect differences.

With the agents, one question used 6 to 9 MCP calls. Each agent has its own limits: together they made 24 MCP calls in the same minute with a limit of 20, and none were blocked.

---

## Microsoft documentation

- [rate-limit-by-key policy](https://learn.microsoft.com/azure/api-management/rate-limit-by-key-policy)
- [llm-token-limit policy](https://learn.microsoft.com/azure/api-management/llm-token-limit-policy)
- [MCP servers in APIM](https://learn.microsoft.com/azure/api-management/mcp-server-overview)
- [Policy fragments](https://learn.microsoft.com/azure/api-management/policy-fragments)
- [Request throttling in APIM](https://learn.microsoft.com/azure/api-management/api-management-sample-flexible-throttling)

## License

[MIT](LICENSE)
