# Details

## How this follows Microsoft's guidance

| Microsoft's guidance | What the toolkit does |
|---|---|
| Rate limits are for short bursts, quotas for longer periods ([source](https://learn.microsoft.com/azure/api-management/api-management-sample-flexible-throttling#rate-limits-and-quotas)) | Limits per minute only. For a daily or monthly budget, add a [quota](https://learn.microsoft.com/azure/api-management/quota-by-key-policy). |
| Set limits from the capacity of the API and the traffic you expect ([source](https://learn.microsoft.com/microsoft-cloud/dev/dev-proxy/concepts/implement-rate-limiting-azure-api-management)) | Steps 1 and 2 measure the traffic. You check the capacity of the backend. |
| `rate-limit` works at product, API and operation level, and only with a subscription key ([source](https://learn.microsoft.com/azure/api-management/rate-limit-policy#usage)) | Uses `rate-limit-by-key`, which also works at All APIs level and without a subscription. |
| In `rate-limit`, the product, API and operation limits apply independently ([source](https://learn.microsoft.com/azure/api-management/rate-limit-policy#elements)) | Applies only one of its limits to each call. In our test, a `rate-limit` default of 20 blocked an API with its own limit of 800. |
| Use a different counter key for each scope ([source](https://learn.microsoft.com/azure/api-management/rate-limit-by-key-policy#usage-notes)) | The key is the caller plus the rule. |
| Start each policy section with `<base />` ([source](https://learn.microsoft.com/azure/api-management/api-management-howto-policies#scopes)) | Needed: without it, an API skips the limits. |
| Limit the tokens of AI models, not only the calls ([source](https://learn.microsoft.com/azure/api-management/mitigate-owasp-api-threats)) | `token-limits.xml` |
| Track limit violations and changes from the baseline ([source](https://learn.microsoft.com/azure/well-architected/service-guides/azure-api-management)) | Step 4 |

A rate limit protects a backend from one caller. To protect it from all callers together, Microsoft also offers [circuit breakers](https://learn.microsoft.com/azure/api-management/backends#circuit-breaker) and [`limit-concurrency`](https://learn.microsoft.com/azure/api-management/limit-concurrency-policy). They aren't part of this toolkit.

## Known gaps

- **APIs without `<base />` in `<inbound>` skip the limits,** and the queries can't see this. The built-in Azure Policy [API Management policies should inherit parent scope policies using \<base /\>](https://learn.microsoft.com/azure/api-management/policy-reference) can list them. Use the effect **Audit**.
- **Rate limits you already have still apply.** Look for them in your products and APIs before step 3.
- **Limits are per caller, not a total for the backend.** With a limit of 600, two applications can send 1,200 calls a minute together.
- **Rate limiting is never exact,** and the queries are estimates. They check every 60-second window in 10-second steps.
- **Several regions or gateways:** each one counts separately.
- **If the REST API behind an MCP tool is blocked, the agent may not notice.** In our test it got a normal answer (HTTP 200) with the 429 message as text.
- **Token use can go a little over the limit.** APIM knows the tokens only after the answer, so the call that crosses the limit still gets through.

## Who is a caller?

A caller is an APIM subscription. Apps that share a subscription share its limit, so give each app its own.

**Calls without a subscription share one counter per rule,** so one busy app can block the others. If these apps sign in with Microsoft Entra, you can give each one its own counter. In the inbound policy of the API, before `<base />`:

```xml
<validate-azure-ad-token tenant-id="YOUR-TENANT-ID" output-token-variable-name="token">
    <audiences>
        <audience>YOUR-API-APP-ID</audience>
    </audiences>
</validate-azure-ad-token>
<set-variable name="rl-caller" value="@(((Jwt)context.Variables["token"]).Claims.GetValueOrDefault("oid", "unknown"))" />
<base />
```

Only use an ID from a token that you have validated. The queries still show these callers together as `no-subscription`, so `what-if.kql` may estimate too many blocked calls.

## Turn on token logs

1. In APIM, go to **Monitoring > Diagnostic settings** and select **Logs related to generative AI gateway**.
2. In the model API, open **Settings > Diagnostic Logs > Azure Monitor** and enable **Log LLM messages**.
3. Leave **Log prompts** and **Log completions** off, because they can contain sensitive data ([how to](https://learn.microsoft.com/azure/api-management/api-management-howto-llm-logs)).

## What we tested

December 2026, on a **classic Developer** instance with made-up APIs, two MCP servers and a Foundry model.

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

For the REST and MCP tests where the limits applied, `what-if.kql` estimated the blocked calls exactly, or within one call.

**Not tested:** v2 tiers, streaming AI answers, formats other than Chat Completions, and several regions. The v2 tiers [count calls differently](https://learn.microsoft.com/azure/api-management/api-management-sample-flexible-throttling#rate-limits-in-classic-versus-v2-tiers), so test again there.
