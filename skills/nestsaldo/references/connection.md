# Connection, permissions and tool map

Enable local MCP for the native NestSaldo app, choose a permission mode,
and copy its connection configuration into your local client's MCP settings. Use the
`nestsaldo` entry under `mcpServers`, with its Streamable HTTP URL and
Authorization bearer header. Keep the app running. Do not put credentials in this skill,
reports, scripts or example arguments. A cloud/remote client cannot reach the
App's loopback address without a separately configured relay.

Restarting the app, stopping or restarting the MCP listener, and switching
permission modes all preserve the endpoint and token. Regenerating or revoking
authorization invalidates the previous token. After regenerating, copy the
updated configuration into your client.

For the brand cutover, authorize a fresh connection in NestSaldo and add its
`nestsaldo` entry to your local client. For connection failures, verify the
running instance, current connection configuration and port with the user.

After installing/updating the skill, reopen the client chat if it has not appeared
in skill discovery. Invoke `$nestsaldo` explicitly or describe a NestSaldo task.
MCP configuration and skill discovery are separate.

## Client configuration formats

Copy the configuration from **Settings → External MCP** in the NestSaldo app (the
settings panel can copy any of these formats directly; replace `<PORT>` and
`<TOKEN>` only if assembling manually):

- **Standard `mcpServers` JSON** (Cursor, Antigravity and compatible clients):
  ```json
  {
    "mcpServers": {
      "nestsaldo": {
        "url": "http://127.0.0.1:<PORT>/mcp",
        "headers": {
          "Authorization": "Bearer <TOKEN>"
        }
      }
    }
  }
  ```
- **Claude Code** (`.mcp.json` or `claude mcp add --transport http nestsaldo http://127.0.0.1:<PORT>/mcp --header "Authorization: Bearer <TOKEN>"`):
  ```json
  {
    "mcpServers": {
      "nestsaldo": {
        "type": "http",
        "url": "http://127.0.0.1:<PORT>/mcp",
        "headers": {
          "Authorization": "Bearer <TOKEN>"
        }
      }
    }
  }
  ```
- **Codex** (`~/.codex/config.toml`):
  ```toml
  [mcp_servers.nestsaldo]
  url = "http://127.0.0.1:<PORT>/mcp"
  http_headers = { Authorization = "Bearer <TOKEN>" }
  ```

## Permissions and discovery

| Mode | Available operations |
| --- | --- |
| `read_only` | Financial context and frozen pages, current valuation, wealth report reads/previews/version diffs, reconciliation session reads, managed products/history and upcoming-action reads, daily investment-review reads, historical overview/series, catalogs, history, analysis, market-data/audit reads, health scans, repair previews/status |
| `read_write` | All reads plus directory maintenance, batch instrument metadata edits, wealth report generation/refresh, ledger previews and commits, quote imports and source selection, reconciliation sessions/attestations, corrections, managed products, data repair and investment-review management |

Use the tools this client lists; do not rediscover before every call. Follow
`nextCursor` if the client's tool list is paged. If a tool is absent, check the
connected instance, `appVersion` and permission mode, then report it as unavailable if needed.
Use `get_context.capabilities` alongside the advertised tools and schemas.
There is no need to inspect every tool before a task.

Ordinary reads call their tool directly. Independent read-only calls may be sent
in parallel as separate requests (JSON-RPC array batches are rejected). For a minimal summary call
`get_financial_context` directly: `get_context` returns identity-bearing
household metadata and is only for unknown instance, `appVersion`, permission, timezone or
history-start metadata (`get_catalog` for unknown vocabulary or entity creation);
reuse both until the context changes. If a minimal-disclosure tool is unavailable,
ask before using an identity-bearing fallback.
Skill updates do not update the App or MCP connection. Analysis tools, including
`compare_financial_attribution`, can maintain derived snapshots under read_only
and carry non-read-only annotations; they grant no ledger permission and never
certify old frozen comparisons.

## Tool groups

| Area | Tools |
| --- | --- |
| Context and recovery | `get_context`, `get_catalog`, `get_operation` |
| Consistent financial summary and gaps | `get_financial_context`, `get_read_page`, `get_financial_context_item` |
| Coherent comparison and attribution link | `compare_financial_attribution`, `get_read_page` |
| Two-state differences, not returns | `compare_financial_context`, `get_read_page` |
| Definitions | `list_icon_choices`, `list_members`, `list_institutions`, `list_groups`, `list_accounts`, `list_instruments`, `list_holdings` |
| Definition maintenance | `create_member`, `update_member`; `create_institution`, `update_institution`; `create_group`, `update_group`; `create_account`, `update_account`, `archive_account`; `create_instrument`, `update_instrument`, `update_instruments_batch`, `archive_instrument`. Member, institution and group archive is `archived` on the matching `update_*` tool |
| Current state | `get_overview`, `get_account_valuations` |
| Wealth reports | `list_wealth_reports`, `get_wealth_report`, `compare_wealth_report_versions`. With `read_write`: `generate_wealth_report` |
| Reconciliation sessions | `list_reconciliation_sessions`, `get_reconciliation_session`, `get_reconciliation_session_page`, `get_reconciliation_item`. With `read_write`: `preview_reconciliation_session`, `preview_reconciliation_attestations` |
| Managed contracts, history and upcoming checks | `get_products`, `list_product_operations`, `get_upcoming_actions` |
| Daily investment review v2 | `list_investment_review_rules`, `preview_investment_review_rule`, `list_investment_review_alerts`, `get_investment_review_alert`, `get_investment_review_coverage`, `list_investment_review_daily_evidence`, `list_investment_review_episode_history`, `list_investment_review_episode_events`, `list_investment_review_suppressions`. With `read_write`: `create_investment_review_rule`, `update_investment_review_rule`, `archive_investment_review_rule`, `acknowledge_investment_review_alert`, `set_investment_review_suppression`, `clear_investment_review_suppression`, `refresh_investment_reviews` |
| Read-only historical view | `get_historical_overview` (`{date, compareTo}` or `{from, to}`) |
| Previews (read_write) | `preview_batch`, `preview_correction`, `preview_reconciliation`, `preview_reconciliation_session`, `preview_reconciliation_attestations`, `preview_product_operation`, `preview_product_terms`, `preview_product_valuation` |
| Commit any preview (read_write) | `commit_plan` with the returned `planId`; the server reads the plan kind |
| History and reports | `list_activities`, `get_activity`, `analyze_period`, `list_contributions`, `get_read_item` |
| Quotes and audit | `get_market_data`, `compare_market_data_import`, `list_agent_market_data`, `import_market_data`, `set_fx_source` |
| Data repair | `scan_data_health`, `preview_data_repair`, `start_data_repair`, `get_data_repair_job` |

Initialize the household and its history starting point in the App. In particular,
ledger recording requires started history; the MCP does not start/reset it or
choose opening balances/costs. This is distinct from importing a position later
in an already started history.

JSON examples in these references are **business-tool arguments**, not raw HTTP requests.
`${...}` denotes a value obtained from the user or a previous response. Replace
all placeholders; never send them as IDs. Values/dates are illustrative, not
verified market information. Reads/previews usually take arguments directly;
mutations take `operationId` and `input`. `commit_plan` may omit `operationId`; other writes still require it. Use UUIDs from successful receipts,
not provisional IDs in a preview.

Managed capabilities are `managed_product_read` and, only with
`read_write`, `managed_product_lifecycle`, `managed_product_terms` and
`managed_product_valuation`. Wealth report capabilities are `wealth_reports_read`
in every mode and `wealth_reports_write` only with `read_write`. Daily
investment-review reads (`investment_review_v2_read`) are available in all
modes. Rule, acknowledgement, suppression and explicit refresh tools also
require `read_write`, which adds `investment_review_v2_write` to capabilities.
These tools update review rules, episodes and derived projections.

## Scale capabilities and permissions

See [paging and batches](paging-and-batches.md). The capabilities are `bounded_read`,
`instrument_paging` and `market_data_batch`. `get_read_page`/`get_read_item` and
bounded contracts are available in every permission mode. `instrument_metadata_batch`
and `update_instruments_batch` require `read_write`.
Missing tools do not authorize filesystem/provider workarounds. Repository bundle updates do not install or enable a real client.

Reconciliation sessions expose `reconciliation_session_read` in every permission
mode, and `reconciliation_session_write` and `reconciliation_attestations` only with `read_write`. Follow [the session workflow](reconciliation-and-corrections.md#account-by-account-sessions-discover-support-first) with the actual session tool names.

## Standardized prompts and resources

The server also advertises standard MCP prompts (`prompts/list`, `prompts/get`) and read-only JSON resources (`resources/list`, `resources/read`, `resources/templates/list`):

- **Prompts**: `net_worth_briefing`, `monthly_close_review`, `data_health_triage`, `investment_return_review`, and (in `read_write` mode only) `reconcile_balances`.
- **Resources**: `nestsaldo://context`, `nestsaldo://catalog`, `nestsaldo://overview/current`, `nestsaldo://data-health/summary`, and `nestsaldo://wealth-reports/index`.
- **Resource templates**: `nestsaldo://wealth-reports/{+id}` (latest saved report summary; accepts raw or percent-encoded period IDs) and `nestsaldo://accounts/{id}` (single account valuation summary).

Weekly report previews default to Monday. Use the report tool with an explicit Sunday start for Sunday-based weeks.

Resources contain no credentials, preserve exact decimal strings and point to the corresponding paged tools when full lists or evidence rows are needed.

## Result representation

Successful payloads are in `structuredContent`. Errors retain readable text.
Use a client that supports structured MCP results.
