# APIM Rate Limit Toolkit

Set rate limits in Azure API Management (APIM) without blocking real applications by mistake.

> Community project. Not an official Microsoft product. Always test outside production first.

It answers three questions:

| Question | File |
|---|---|
| Which calls would my limits block? | [`queries/what-if.kql`](queries/what-if.kql) |
| How do I apply one default limit, plus exceptions? | [`policies/rate-limits.xml`](policies/rate-limits.xml) |
| Who is being blocked now? | [`queries/watch-429.kql`](queries/watch-429.kql) |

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
4. Run it, and adjust the limits until you're happy with the result.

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

Run [`watch-429.kql`](queries/watch-429.kql). It separates calls blocked by APIM rate limits from calls blocked by the backend.
To be notified, use it in an [Azure Monitor alert](https://learn.microsoft.com/azure/azure-monitor/alerts/alerts-create-log-alert-rule).

## Good to know

- **Limits are per caller.** A caller is an APIM subscription. Apps that share a subscription share its limit.
- **Calls without a subscription share one counter per rule,** so one busy app can block the others. Give each app its own subscription where you can.
- **APIs without `<base />` in their inbound policy skip this fragment.** The what-if query can't see this, so check those APIs one by one.
- **Why not the simpler `rate-limit` policy?** APIM doesn't allow it at All APIs level, and it ignores calls without a subscription. Its limits also add up: in our test, a default of 20 blocked an API that had its own limit of 800.
- **Rate limiting is never exact.** The query is an estimate too: it counts by clock minute, while the classic tiers use a sliding window.
- **AI models also need token limits.** Counting calls doesn't control tokens. See [`llm-token-limit`](https://learn.microsoft.com/azure/api-management/llm-token-limit-policy).
- **Several regions or gateways?** Each one counts separately.
- **Your exports may contain sensitive data.** Don't commit query results to Git.

## What has been tested

Tested in December 2026 on a **classic Developer** instance with made-up APIs. **Not tested on the v2 tiers**, which [count calls differently](https://learn.microsoft.com/azure/api-management/api-management-sample-flexible-throttling), so test again there.

| Test | Limit | Calls sent | Calls allowed |
|---|---|---|---|
| API that isn't listed (default) | 20 | 40 | 20 |
| Same API, another caller | 20 | 40 | 20 |
| Operation with its own limit | 60 | 90 | 60 |
| API limit shared by two operations | 30 | 50 | 30 |
| Higher limit, ID typed in different case | 100 | 130 | 100 |
| Exempt operation | none | 150 | 150 |
| Calls without a subscription | 20 | 40 | 20 |
| API without `<base />` (known gap) | not applied | 40 | 40 |

In the same run, `what-if.kql` predicted the number of blocked calls exactly for every limited API. The test sent short bursts within one clock minute. Real traffic is less regular, so expect small differences.

You can repeat the tests in your own **lab** subscription. This creates resources that cost money:

```bash
az group create -n rg-apim-ratelimit-lab -l uaenorth
az deployment group create -g rg-apim-ratelimit-lab -n lab -f lab/main.bicep
python lab/test.py <azure-subscription-id> rg-apim-ratelimit-lab
az group delete -n rg-apim-ratelimit-lab      # when you're done
```

## Microsoft documentation

- [rate-limit-by-key policy](https://learn.microsoft.com/azure/api-management/rate-limit-by-key-policy)
- [Policy fragments](https://learn.microsoft.com/azure/api-management/policy-fragments)
- [Request throttling in APIM](https://learn.microsoft.com/azure/api-management/api-management-sample-flexible-throttling)

## License

[MIT](LICENSE)
