# Rate Limit Toolkit for Azure API Management

> Community project. Not an official Microsoft product. Always test outside production first.

**Set rate limits in Azure API Management (APIM) without blocking real applications by mistake.**

A rate limit protects your backends from too many calls: a busy app, a script with a bug, or an AI agent stuck in a loop. If the limit is too low, it blocks the applications you want to protect. This toolkit helps you choose the right numbers from your own logs, for **REST APIs, MCP servers and AI models**.

## How rate limiting works

A rate limit is the number of calls a caller can make per minute. APIM checks it before the call reaches your backend:

```
  CALLERS                      APIM                       BACKENDS

  Apps       ──┐     ┌──────────────────────┐       ┌──►  REST APIs
  AI agents  ──┼──►  │ Too many calls from  │  No   │
  Scripts    ──┘     │ this caller?         │ ──────┼──►  MCP servers
                     └──────────┬───────────┘       │
                                │ Yes               └──►  AI models
                                ▼
                     429 Too Many Requests
                     The backend isn't called
```

A caller is an APIM subscription, ideally one per app. Each caller has its own counter, so one busy app doesn't use up the limit of the others.

What you limit depends on the backend:

| Backend | What to limit | APIM policy |
|---|---|---|
| **REST APIs** | Calls | `rate-limit-by-key` |
| **MCP servers** | Calls: every message counts, not only tool calls | `rate-limit-by-key` |
| **AI models** | Calls **and tokens**, because one call can use 50 tokens or 50,000 | `rate-limit-by-key` and `llm-token-limit` |

The hard part is choosing the number: too low blocks real applications, too high protects nothing.

## What this toolkit does

It helps you find that number and apply it, in four steps:

| Step | Question | File |
|---|---|---|
| **1. Measure** | Who calls what, and which limit would fit? | [`usage.kql`](queries/usage.kql) |
| **2. Check** | Which past calls would these limits have blocked? | [`what-if.kql`](queries/what-if.kql) |
| **3. Apply** | How do I set them? | [`rate-limits.xml`](policies/rate-limits.xml) |
| **4. Watch** | Who is blocked, and by what? | [`watch-429.kql`](queries/watch-429.kql) |

There is nothing to install. The queries only read logs, and nothing changes until you apply the policy yourself in step 3.

## Before you start

- APIM gateway logs must go to Log Analytics, in **resource-specific** tables ([how to](https://learn.microsoft.com/azure/api-management/monitor-api-management)).
- You need read access to that workspace, and permission to edit policies in APIM.
- The Consumption tier isn't supported, because it doesn't have `rate-limit-by-key`.

To run a query, open your APIM instance in the Azure portal, select **Monitoring > Logs**, paste the file and edit the block marked `EDIT HERE`. If it's slow, start with `7d`.

## Step 1: Measure

Run [`usage.kql`](queries/usage.kql). Example, with made-up data (some columns left out):

| Rule | Caller | SuggestedLimit | Note | PeakPerMinute | SharePercent | FailedPercent |
|---|---|---|---|---|---|---|
| records-api/get-records | sync-job | 300 | | 240 | 71.2 | 0 |
| orders-api/list-orders | mobile-app | 60 | | 45 | 12.4 | 0.3 |
| billing-api/get-bill | web-shop | | Fix errors first | 6 | 1.8 | 100 |

- **SuggestedLimit** is the busiest minute of any caller, plus 25%. It's a starting point: also check what your backend can handle.
- **A very busy caller** isn't always a good one. Ask the owner if the volume is expected before you make room for it.
- **Fix errors first:** at least half of the calls fail. Fix the cause before you choose a limit.

## Step 2: Check

Put your default limit and your exceptions in [`what-if.kql`](queries/what-if.kql) and run it. Example with a default of 20:

| Result | Rule | Source | Caller | Limit | PeakPerMinute | BlockedPercent |
|---|---|---|---|---|---|---|
| Would block calls | records-api | Default | sync-job | 20 | 240 | 89.6 |
| OK | orders-api/list-orders | Operation | mobile-app | 60 | 45 | 0 |

**Source = Default** means that you haven't listed this API. Change the limits until every blocked call in the result is one you want to block.

## Step 3: Apply

1. In APIM, go to **APIs > Policy fragments > Create**. Name it `rate-limits`.
2. Paste [`rate-limits.xml`](policies/rate-limits.xml) and enter the limits from step 2 in its `EDIT HERE` block.
3. Go to **APIs > All APIs** and open the policy editor. **Save a copy of the current policy.**
4. Add this line inside `<inbound>`. Keep the rest as it is, and don't add `<base />` (APIM doesn't allow it at this level):

   ```xml
   <include-fragment fragment-id="rate-limits" />
   ```

The limit of the operation is used first, then the limit of the API, then the default. The operations of an API share its limit, and an API that you haven't listed gets the default for all its operations together.

**To undo it,** remove the line and save.

## Step 4: Watch

Run [`watch-429.kql`](queries/watch-429.kql). It separates calls blocked by a rate limit, by a token limit and by the backend. To be notified, use it in an [Azure Monitor alert](https://learn.microsoft.com/azure/azure-monitor/alerts/alerts-create-log-alert-rule).

## Roll out safely

Do one environment at a time. Each one has its own traffic, so repeat steps 1 and 2 with its own logs.

| | Development | Test (UAT) | Production |
|---|---|---|---|
| **Before** | Steps 1 and 2. Owners agree with the limits of their APIs. | Steps 1 and 2 again | Steps 1 and 2 again, on at least 30 days |
| **Check** | APIs that [skip the limits](docs/details.md#known-gaps) | Apps wait and try again after a 429 | A person is ready to undo it, and an alert is on |
| **Apply** | Any time | Agreed window | Agreed window, at a quiet time |
| **Watch** | A few days | At least one normal week | Closely on the first day, then every week |
| **Undo if** | An app you didn't expect is blocked | Same | Same |

## What your applications should do

A rate limit is a safety net. Applications should rarely reach it:

- **After a 429, wait** for the number of seconds in the `Retry-After` header, then try again. Retrying at once only creates more calls.
- **Make fewer calls:** keep recent answers for a short time, and don't repeat the same request.
- **Use one key per application.** If many people use the application, it should also limit each of them, because APIM sees only one caller.

## MCP servers

The same four steps apply. In the limits list, use the **API ID** of the MCP server, such as `docs-mcp`.

- **Every message counts, not only tool calls.** Connecting and listing the tools used 3 calls in our test.
- **A tool built from a REST API counts twice:** for the MCP server and for the REST API. Keep the limit of the MCP server the lower of the two, so the agent gets a clear 429.

## AI models

Limit the calls as above. Then add a token limit:

1. [Turn on token logs](docs/details.md#turn-on-token-logs), and wait for a few days of normal traffic.
2. Run [`what-if-tokens.kql`](queries/what-if-tokens.kql) with your token limits, **before** you apply them.
3. Create a fragment named `token-limits` from [`token-limits.xml`](policies/token-limits.xml). In **each model API**, add this line inside `<inbound>`, after `<base />`:

   ```xml
   <include-fragment fragment-id="token-limits" />
   ```

It works with OpenAI Chat Completions and Responses, Google Vertex AI, and Anthropic Messages (v2 tiers only). We tested Chat Completions.

## More

- [Details](docs/details.md): how it follows Microsoft's guidance, known gaps, callers without a subscription, and test results.

Query results can contain sensitive data. Don't commit them to Git.

[MIT license](LICENSE)
