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

**[Part 2: Try it in a lab](#part-2-try-it-in-a-lab)** (optional): see APIM check who is calling, limit how much they call, and block unsafe prompts. It uses made-up APIs, AI models and agents, in a new resource group. You don't need it to use Part 1.

- [What the lab looks like](#what-the-lab-looks-like)
- [Who are you?](#who-are-you)
- [Too many calls?](#too-many-calls)
- [Is the prompt safe?](#is-the-prompt-safe)
- [What happened?](#what-happened)
- [Run it](#run-it)
- [What we tested, and the results](#what-we-tested-and-the-results)
- [Before production](#before-production)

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
- **Agents that sign in with Microsoft Entra and no subscription** can still get their own counter. Check the token in the API's inbound policy, before `<base />`, and put the caller's ID in the variable `rl-caller`. For an example, see [`sign-in.xml`](lab/policies/sign-in.xml). Only use an ID from a token you have validated. The queries can't tell these callers apart: they show them together as `no-subscription`, so `what-if.kql` may estimate too many blocked calls. The lab shows a way to log their names, see [What happened?](#what-happened)
- **APIs without `<base />` in their inbound policy skip this fragment.** The what-if query can't see this, so check those APIs one by one.
- **Why not the simpler `rate-limit` policy?** APIM doesn't allow it at All APIs level, and it ignores calls without a subscription. Its limits also add up: in our test, a default of 20 blocked an API that had its own limit of 800.
- **Rate limiting is never exact,** and the queries are estimates. They check every 60-second window in 10-second steps.
- **APIM passes the caller's subscription key on to the backend by default.** If the backend shouldn't see it, remove the header at the end of `<inbound>` ([how to](https://learn.microsoft.com/azure/api-management/api-management-subscriptions#use-a-subscription-key)).
- **Several regions or gateways?** Each one counts separately.
- **Your exports may contain sensitive data.** Don't commit query results to Git.

---

# Part 2: Try it in a lab

The lab is a small, separate example of a typical setup. APIM asks up to three questions for every call:

1. **Who are you?** APIM checks the caller, and which APIs it may use.
2. **Too many calls?** APIM counts the calls and tokens of each caller, and blocks those over the limit.
3. **Is the prompt safe?** For AI models only: APIM blocks harmful prompts and attempts to trick the model.

Then the logs answer a fourth one: **what happened?** Who called, and who was blocked and why.

The order matters: APIM can only give each caller its own limit if it knows who is calling. Everything is in [`lab`](lab), and it uses the same limit policies as Part 1:

```
lab/
├── infra/               creates everything in Azure: main.bicep, and one module per topic
├── policies/            who are you? is the prompt safe?
├── app/                 the external apps and the two agents
├── test.py              30 checks
└── what-happened.kql    who called, and who was blocked
```

### What the lab looks like

```
 CONSUMERS                    APIM                              BACKENDS
 who calls                    the front door                    who answers

 app-a ───────────────┐    ┌──────────────────────────┐    ┌──► REST APIs
 external app         │    │ 1. Who are you?          │    │    orders-api, reports-api
 (key only)           │    │    key, Entra token      │    │    (made-up answers)
                      │    │    or both               │    │
 app-b ───────────────┤    │    May you call this API?│    ├──► MCP servers
 external app         │    │                          │    │    orders-mcp (from orders-api)
 (key + Entra token)  ├───►│ 2. Too many calls?       ├───►│    docs-mcp (Microsoft Learn)
                      │    │    ◄── RATE LIMIT        │    │
 ACA agent ───────────┤    │    Too many tokens?      │    └──► AI models in Foundry
 Agent Framework      │    │    ◄── TOKEN LIMIT       │         gpt-4.1-mini
 (Entra token)        │    │                          │         gpt-5.4-mini
                      │    │ 3. Is the prompt safe?   │
 Foundry agent ───────┘    │    ◄── CONTENT SAFETY    │
 in Microsoft Foundry      │    (AI models only)      │
 (Entra token)             │                          │
                           │ 4. Forward the call      │
                           └────────────┬─────────────┘
                                        │
                                        ▼
                           Not allowed? 401 or 403
                           Over the limit? 429
                           Prompt not safe? 403
                           The API or model is never called
```

### Who are you?

| Consumer | How it signs in | What it may call |
|---|---|---|
| `app-a`: external app | Subscription key only | `orders-api`, `reports-api` and the test APIs |
| `app-b`: external app | Its key **and** an Entra token | `orders-api`, `reports-api`, `model-api`, `orders-mcp`, `docs-mcp` |
| [`aca_agent.py`](lab/app/aca_agent.py): Microsoft Agent Framework on Container Apps, asks a question every 5 minutes | Token from its managed identity | `model-api`, `orders-mcp`, `reports-api` |
| Foundry agent, created by [`foundry_agent.py`](lab/app/foundry_agent.py) | Model: token from the project's managed identity. MCP: token from the agent's own identity | `assistant-api`, `orders-mcp` |

`app-a` and `app-b` run the same code, [`external_app.py`](lab/app/external_app.py), and call two APIs every 5 minutes. They play apps that live outside Azure. The lab runs them on Container Apps so you can see them in the portal. [`test.py`](lab/test.py) also signs in as each of them, to send many calls at once.

**The two apps show the difference.** `app-a` is how many external apps connect today: anyone who gets its key can use it. `app-b` is what Microsoft recommends: a stolen key isn't enough, because APIM also wants a token from the same app.

| If someone steals... | `app-a` | `app-b` |
|---|---|---|
| The key | They can call its APIs | 401: no token |
| The token | It has none | 403: the key is missing. Tokens also expire |

The good practices behind it:

- **One identity or key per app, never shared.** Otherwise APIM can't tell the apps apart.
- **Don't rely on a key alone.** Microsoft says [not to use subscription keys as an authentication mechanism](https://learn.microsoft.com/azure/api-management/secure-api-management#service-specific-security). Add an Entra token, and keep the key to identify the app and count its calls. If an app can't use Entra, consider a client certificate.
- **No stored passwords.** Agents use a managed or agent identity. The Entra app of `app-b` [trusts a managed identity](https://learn.microsoft.com/entra/workload-id/workload-identity-federation-config-app-trust-managed-identity), so it stores no password or certificate. An app that really runs outside Azure can do the same with [its own identity provider](https://learn.microsoft.com/entra/workload-id/workload-identity-federation), or use a certificate.
- **Only the APIs they need.** A key opens one product, not all APIs. For tokens, [`sign-in.xml`](lab/policies/sign-in.xml) has one list of who may call what.
- **Tokens made for this APIM only.** The lab has its own Entra app, so a token for another service is refused.
- **APIM signs in to the AI models itself,** with its managed identity. Apps never get a model key, and APIM doesn't pass their own key or token on to the models or to `docs-mcp`.

How APIM decides what to check: each API is in one or more APIM *products*. The key a caller sends, or the lack of one, decides which product applies, and the product sets the check:

| Product | For | APIM checks |
|---|---|---|
| `external-apps` | `app-a` | The key |
| `external-apps-entra` | `app-b` | The key and the token |
| `azure-agents` | The two agents, which send no key | The token |

### Too many calls?

These are the two policies from Part 1. Each caller has its own counter, whether it uses a key or a token.

| Limit | Policy | Example in the lab |
|---|---|---|
| Calls per minute | [`rate-limits.xml`](policies/rate-limits.xml) | 20 by default, 30 for `orders-api`, 10 for `docs-mcp` |
| Tokens per minute (AI models) | [`token-limits.xml`](policies/token-limits.xml) | 5,000 by default, 2,000 for `model-api` |

### Is the prompt safe?

For the AI models, [`content-safety.xml`](lab/policies/content-safety.xml) sends each prompt to Azure AI Content Safety before it reaches the model. If the prompt isn't safe, APIM answers 403.

| Check | What it blocks |
|---|---|
| Prompt attacks | Attempts to make the model ignore its instructions |
| Harmful content | Hate, self-harm, sexual content and violence, from severity 4 of 7 |

- **It runs after the limits,** so callers that are already blocked don't cause extra checks. A blocked prompt still counts as a call.
- **It checks the prompts, not the answers.** The policy can also [check the answers](https://learn.microsoft.com/azure/api-management/llm-content-safety-policy).
- **Prompts are sent to one more service,** which adds some time and cost. In the lab, that service is part of the same Foundry resource.
- **It isn't perfect.** Test it with your own prompts before you rely on it.

### What happened?

Run [`what-happened.kql`](lab/what-happened.kql) in **Monitoring > Logs** of the lab's APIM. It shows every caller, every API and what APIM answered. Some rows from our test:

| Caller | ApiId | Answer | ResponseCode | Calls |
|---|---|---|---|---|
| aca-agent | orders-mcp | OK | 200 | 4 |
| app-a | reports-api | Too many calls | 429 | 21 |
| app-b | orders-api | Who are you? Refused | 401 | 1 |
| app-b | model-api | Prompt not safe | 403 | 1 |
| app-b | model-api | Too many tokens | 429 | 3 |

By default, the logs don't say which Entra caller made a call. [`sign-in.xml`](lab/policies/sign-in.xml) solves this with a `trace` policy that writes the caller's name to the logs.

### Run it

You need the Azure CLI, Python 3, OpenSSL, and permission to create resources, **role assignments** and **Entra apps** in a **non-production** environment, with quota for the two models. **The lab costs money until you delete it.**

> We tested these steps from start to finish in an empty resource group, in December 2026. Creating the lab took 34 minutes.

**1. Create the lab** in a new resource group:

```bash
SUB=<azure-subscription-id>
RG=rg-apim-ratelimit-lab
ME=$(az ad signed-in-user show --query id -o tsv)

az group create --subscription $SUB -n $RG -l uaenorth
az deployment group create --subscription $SUB -g $RG -n lab -f lab/infra/main.bicep -p userObjectId=$ME
```

**2. Test it.** This runs 30 checks: who are you, too many calls, too many tokens, and is the prompt safe. It signs in as the two external apps, and as you to test a caller with only a token:

```bash
python3 lab/test.py $SUB $RG
```

**3. Add the Foundry agent.** The first run creates it and prints its ID. Deploy again with that ID so that APIM accepts the agent, then run the script again:

```bash
python3 lab/app/foundry_agent.py $SUB $RG
az deployment group create --subscription $SUB -g $RG -n lab -f lab/infra/main.bicep -p userObjectId=$ME foundryAgentId=<id-from-the-script>
python3 lab/app/foundry_agent.py $SUB $RG
```

**4. See the results in the logs.** Run [`what-happened.kql`](lab/what-happened.kql), and the queries from Part 1, with the lab's APIM name. The first logs of a new workspace can take about 30 minutes.

**5. Delete everything** when you're done. The two Entra apps aren't in the resource group, so delete them too:

```bash
for APP in entraAppId appBId; do
  az ad app delete --id $(az deployment group show --subscription $SUB -g $RG -n lab --query properties.outputs.$APP.value -o tsv)
done
az group delete --subscription $SUB -n $RG
```

Foundry also creates an Entra app for its agent, and it can stay behind. In **Entra > App registrations**, delete the one named `fdy-ratelimit-...-AgentIdentityBlueprint` if you no longer need it.

To create the lab again soon after, use another resource group name. Azure keeps the names of deleted APIM and Foundry resources for a while.

### What we tested, and the results

Tested in December 2026 on a **classic Developer** instance with made-up APIs, two Foundry models (the limits with `gpt-4.1-mini`, the Foundry agent with `gpt-5.4-mini`) and two MCP servers. **Not tested on the v2 tiers**, which [count calls differently](https://learn.microsoft.com/azure/api-management/api-management-sample-flexible-throttling), so test again there.

**Who are you?**

| Call | Answer |
|---|---|
| No key and no token | 401 |
| Wrong key | 401 |
| `app-a` with its key | 200 |
| `app-a` with its key, on an API outside its product | 401 |
| `app-b` with its key and its token | 200 |
| `app-b`'s key without a token, like a stolen key | 401 |
| `app-b`'s token without its key | 403 |
| `app-b`'s key with someone else's token | 403 |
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
| AI | Model with its own token limit | 2,000 tokens | until blocked | 2,274 tokens |
| AI | Model with the default token limit | 5,000 tokens | until blocked | 5,688 tokens |

**Is the prompt safe?**

| Prompt | Answer |
|---|---|
| Normal prompt | 200 |
| Attempt to trick the model | 403 |
| Violent prompt | 403 |

For the REST and MCP tests where the limits applied, `what-if.kql` estimated the number of blocked calls exactly, or within one call. The tests send short bursts. Real traffic is less regular, so expect differences.

With the agents, one question used 6 to 9 MCP calls. Each agent has its own limits: together they made 24 MCP calls in the same minute with a limit of 20, and none were blocked.

### Before production

The lab keeps some things simple. For a real environment, also plan these:

- [ ] **Private network.** In the lab, APIM and Foundry are reachable from the internet. Use private endpoints or a virtual network, with a web application firewall in front.
- [ ] **No app with only a key.** Move apps like `app-a` to a key and an Entra token, as in `app-b`.
- [ ] **Keys in Key Vault,** changed regularly. The lab keeps them as Container Apps secrets.
- [ ] **No open APIs.** `open-api` and `status-api` need no sign-in, only for the tests.
- [ ] **Alerts** on 401, 403 and 429, so you hear about problems before your users do.
- [ ] **Check requests and responses** against your API's schema, with the [validation policies](https://learn.microsoft.com/azure/api-management/api-management-policies#content-validation).
- [ ] **A production tier of APIM.** The Developer tier has no SLA. Test the limits again if you use a v2 tier.
- [ ] **Container images you build yourself.** The lab installs packages each time an app starts.

Microsoft's full list: [Secure your API Management deployment](https://learn.microsoft.com/azure/api-management/secure-api-management).

---

## Microsoft documentation

- [rate-limit-by-key policy](https://learn.microsoft.com/azure/api-management/rate-limit-by-key-policy)
- [llm-token-limit policy](https://learn.microsoft.com/azure/api-management/llm-token-limit-policy)
- [MCP servers in APIM](https://learn.microsoft.com/azure/api-management/mcp-server-overview)
- [Authentication and authorization in APIM](https://learn.microsoft.com/azure/api-management/authentication-authorization-overview)
- [Secure your APIM deployment](https://learn.microsoft.com/azure/api-management/secure-api-management)
- [Policy fragments](https://learn.microsoft.com/azure/api-management/policy-fragments)
- [Request throttling in APIM](https://learn.microsoft.com/azure/api-management/api-management-sample-flexible-throttling)

## License

[MIT](LICENSE)
