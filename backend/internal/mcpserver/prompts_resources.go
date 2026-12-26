package mcpserver

import (
	"context"
	"errors"
	"fmt"
	"net/url"
	"regexp"
	"strings"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/agentcapability"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/account"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/catalog"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/history"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/household"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/marketdata"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/portfolio"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/wire"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/jsoncodec"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/settings"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/version"
	"github.com/modelcontextprotocol/go-sdk/mcp"
)

const (
	resourceURIContext          = "nestsaldo://context"
	resourceURICatalog          = "nestsaldo://catalog"
	resourceURIOverviewCurrent  = "nestsaldo://overview/current"
	resourceURIDataHealth       = "nestsaldo://data-health/summary"
	resourceURIWealthReportsIdx = "nestsaldo://wealth-reports/index"
	resourceTemplateWealthRep   = "nestsaldo://wealth-reports/{+id}"
	resourceTemplateAccount     = "nestsaldo://accounts/{id}"

	resourceJSONMIME           = "application/json"
	maxResourceWealthIndexRows = 24
)

var (
	civilDatePattern = regexp.MustCompile(`^\d{4}-\d{2}-\d{2}$`)
	yearMonthPattern = regexp.MustCompile(`^\d{4}-\d{2}$`)
	currencyPattern  = regexp.MustCompile(`^[A-Z]{3}$`)
)

func (s *Service) registerPromptsAndResources(set *toolSet, mode string) {
	if set == nil || set.server == nil {
		return
	}
	s.registerPrompts(set, mode)
	s.registerResources(set, mode)
}

func (s *Service) registerPrompts(set *toolSet, mode string) {
	srv := set.server

	srv.AddPrompt(&mcp.Prompt{
		Name:        "net_worth_briefing",
		Title:       "Household Net Worth Briefing",
		Description: "Summarize household assets, liabilities, net worth and valuation gaps without fabricating missing values.",
		Arguments: []*mcp.PromptArgument{
			{
				Name:        "asOfDate",
				Title:       "As-of date",
				Description: "Optional civil date (YYYY-MM-DD) in the ledger time zone. Omit for current balances.",
			},
			{
				Name:        "currency",
				Title:       "Currency filter",
				Description: "Optional ISO 4217 currency code (for example USD, CNY, SGD) to highlight.",
			},
		},
	}, func(_ context.Context, req *mcp.GetPromptRequest) (*mcp.GetPromptResult, error) {
		args := promptArgs(req)
		asOfDate, err := optionalDateArg(args, "asOfDate")
		if err != nil {
			return nil, err
		}
		currency, err := optionalCurrencyArg(args, "currency")
		if err != nil {
			return nil, err
		}
		var b strings.Builder
		b.WriteString("Prepare a concise, exact household net worth briefing from NestSaldo.\n")
		if asOfDate != "" {
			fmt.Fprintf(&b, "- Target date: %s (use `get_financial_context` with `date=%s` or `get_historical_overview`).\n", asOfDate, asOfDate)
		} else {
			b.WriteString("- Target date: current valuation (call `get_financial_context` directly for minimal disclosure, or read `nestsaldo://overview/current`).\n")
		}
		if currency != "" {
			fmt.Fprintf(&b, "- Highlight balances and exposure in %s alongside household base-currency totals.\n", currency)
		}
		b.WriteString("- Keep exact decimal strings and currencies. Surface `missingInputs` and known subtotals separately; never treat missing valuations as zero.\n")
		b.WriteString("- If any section returns `nextCursor` or `hasMore`, page through `get_read_page` before claiming a list is complete.\n")
		return promptResult("Household net worth briefing workflow", b.String()), nil
	})

	srv.AddPrompt(&mcp.Prompt{
		Name:        "monthly_close_review",
		Title:       "Monthly Close & Wealth Report Review",
		Description: "Review valuation health, closed-period wealth reports, cash flows and original-currency changes.",
		Arguments: []*mcp.PromptArgument{
			{
				Name:        "period",
				Title:       "Target month",
				Description: "Optional month in YYYY-MM format (for example 2026-11). Omit for the latest closed month.",
			},
		},
	}, func(_ context.Context, req *mcp.GetPromptRequest) (*mcp.GetPromptResult, error) {
		args := promptArgs(req)
		period, err := optionalMonthArg(args, "period")
		if err != nil {
			return nil, err
		}
		var b strings.Builder
		b.WriteString("Run a NestSaldo monthly close and wealth report review.\n")
		if period != "" {
			fmt.Fprintf(&b, "1. Locate the %s period using `list_wealth_reports` (kind=`month`, year=`%s`).\n", period, period[:4])
		} else {
			b.WriteString("1. Call `list_wealth_reports` (kind=`month`) to identify the most recently closed month and check whether it is generated, missing or stale.\n")
		}
		b.WriteString("2. Check `scan_data_health` (or `nestsaldo://data-health/summary`) so missing prices, FX rates or stale snapshots are disclosed before interpreting totals.\n")
		if mode == ReadWrite {
			b.WriteString("3. If the target closed period is missing or stale, ask or proceed as instructed to call `generate_wealth_report`, then read the saved report via `get_wealth_report`.\n")
		} else {
			b.WriteString("3. Permission mode is `read_only`: read existing saved versions or previews via `get_wealth_report` without attempting `generate_wealth_report`.\n")
		}
		b.WriteString("4. Summarize household-total opening/closing net worth, cash flows, investment returns, allocation changes, debt repayments and each original currency separately. Use `compare_wealth_report_versions` if multiple versions exist.\n")
		return promptResult("Monthly close and wealth report review workflow", b.String()), nil
	})

	srv.AddPrompt(&mcp.Prompt{
		Name:        "data_health_triage",
		Title:       "Data Health & Valuation Gap Triage",
		Description: "Audit missing account values, market prices, FX rates and stale snapshots and outline safe remediation steps.",
		Arguments: []*mcp.PromptArgument{
			{
				Name:        "fromDate",
				Title:       "Start date",
				Description: "Optional start civil date (YYYY-MM-DD) to prioritize in triage.",
			},
			{
				Name:        "toDate",
				Title:       "End date",
				Description: "Optional end civil date (YYYY-MM-DD) to prioritize in triage.",
			},
		},
	}, func(_ context.Context, req *mcp.GetPromptRequest) (*mcp.GetPromptResult, error) {
		args := promptArgs(req)
		fromDate, err := optionalDateArg(args, "fromDate")
		if err != nil {
			return nil, err
		}
		toDate, err := optionalDateArg(args, "toDate")
		if err != nil {
			return nil, err
		}
		var b strings.Builder
		b.WriteString("Audit valuation data health in NestSaldo.\n")
		b.WriteString("1. Run `scan_data_health` and page any remaining `issues` with `get_read_page` until complete.\n")
		if fromDate != "" || toDate != "" {
			fmt.Fprintf(&b, "2. Focus prioritization on gaps intersecting [%s .. %s].\n", fallbackText(fromDate, "history origin"), fallbackText(toDate, "today"))
		} else {
			b.WriteString("2. Group findings by missing prices, missing FX rates, missing account values and stale snapshots.\n")
		}
		b.WriteString("3. Run `preview_data_repair` to separate provider-repairable targets from blocked prerequisites requiring manual quotes or user input.\n")
		if mode == ReadWrite {
			b.WriteString("4. Only after confirming sources with the user, use `compare_market_data_import` + `import_market_data` for manual quotes, or `start_data_repair` followed by polling `get_data_repair_job` and re-running `scan_data_health`.\n")
		} else {
			b.WriteString("4. Permission mode is `read_only`: present an actionable remediation checklist without issuing writes or repair jobs.\n")
		}
		return promptResult("Data health and valuation gap triage workflow", b.String()), nil
	})

	srv.AddPrompt(&mcp.Prompt{
		Name:        "investment_return_review",
		Title:       "Investment Return & Attribution Review",
		Description: "Explain why net worth changed over a closed date range, distinguishing cash flows from investment returns.",
		Arguments: []*mcp.PromptArgument{
			{
				Name:        "fromDate",
				Title:       "Start date",
				Description: "Optional inclusive start date (YYYY-MM-DD).",
			},
			{
				Name:        "toDate",
				Title:       "End date",
				Description: "Optional inclusive end date (YYYY-MM-DD).",
			},
			{
				Name:        "scope",
				Title:       "Scope",
				Description: "Optional focus such as household, an account name/ID or an instrument symbol/ID.",
			},
		},
	}, func(_ context.Context, req *mcp.GetPromptRequest) (*mcp.GetPromptResult, error) {
		args := promptArgs(req)
		fromDate, err := optionalDateArg(args, "fromDate")
		if err != nil {
			return nil, err
		}
		toDate, err := optionalDateArg(args, "toDate")
		if err != nil {
			return nil, err
		}
		scope := strings.TrimSpace(args["scope"])
		var b strings.Builder
		b.WriteString("Analyze investment returns and asset-change attribution in NestSaldo.\n")
		if fromDate != "" && toDate != "" {
			fmt.Fprintf(&b, "- Period: %s through %s.\n", fromDate, toDate)
		} else {
			b.WriteString("- Choose a closed date range (defaulting to the latest confirmed complete closed period if unspecified).\n")
		}
		if scope != "" {
			fmt.Fprintf(&b, "- Resolve `%s` via `list_accounts` or `list_instruments` before querying scoped analysis.\n", scope)
		}
		b.WriteString("- Use `compare_financial_attribution` for two-state change decomposition and `analyze_period` / `list_contributions` for return rates and contributors.\n")
		b.WriteString("- Keep endpoint balance movements distinct from investment returns, preserve exact decimal strings and report coverage/missing inputs explicitly.\n")
		return promptResult("Investment return and attribution review workflow", b.String()), nil
	})

	if mode == ReadWrite {
		srv.AddPrompt(&mcp.Prompt{
			Name:        "reconcile_balances",
			Title:       "Account Balance & Holding Reconciliation",
			Description: "Guide an evidenced, preview-first reconciliation session without fabricating balances or booking adjustments as income/expense.",
			Arguments: []*mcp.PromptArgument{
				{
					Name:        "accountId",
					Title:       "Account ID",
					Description: "Optional account UUID to focus on.",
				},
				{
					Name:        "asOfDate",
					Title:       "Statement date",
					Description: "Optional statement civil date (YYYY-MM-DD).",
				},
			},
		}, func(_ context.Context, req *mcp.GetPromptRequest) (*mcp.GetPromptResult, error) {
			args := promptArgs(req)
			asOfDate, err := optionalDateArg(args, "asOfDate")
			if err != nil {
				return nil, err
			}
			accountID := strings.TrimSpace(args["accountId"])
			if accountID != "" {
				if _, err := domain.ParseAccountID(accountID); err != nil {
					return nil, fail("validation", "accountId must be a valid account UUID")
				}
			}
			var b strings.Builder
			b.WriteString("Conduct a safe, evidenced NestSaldo reconciliation.\n")
			if accountID != "" {
				fmt.Fprintf(&b, "1. Inspect account `%s` via `get_account_valuations` (or `nestsaldo://accounts/%s`) and existing `list_reconciliation_sessions`.\n", accountID, accountID)
			} else {
				b.WriteString("1. Check `list_reconciliation_sessions` and `list_accounts` to identify the account(s) being reconciled.\n")
			}
			if asOfDate != "" {
				fmt.Fprintf(&b, "2. Anchor statement evidence to %s.\n", asOfDate)
			} else {
				b.WriteString("2. Confirm the exact statement date, currency and evidenced balance/quantity/cost with the user.\n")
			}
			b.WriteString("3. Never fabricate reconciliation evidence and never book balance reconciliation as ordinary income or expense.\n")
			b.WriteString("4. Use `preview_reconciliation` or `preview_reconciliation_session` / `preview_reconciliation_attestations`, inspect normalized effects, obtain explicit user confirmation for each attested point, then commit with `commit_plan` and verify by reading back current state.\n")
			return promptResult("Account balance and holding reconciliation workflow", b.String()), nil
		})
	}
}

func (s *Service) registerResources(set *toolSet, mode string) {
	srv := set.server
	instanceID := s.config.InstanceID

	srv.AddResource(&mcp.Resource{
		URI:         resourceURIContext,
		Name:        "context",
		Title:       "Household & Instance Context",
		Description: "Safe NestSaldo instance metadata, app version, permission mode, household metadata, history origin and capability summary. Contains no credentials.",
		MIMEType:    resourceJSONMIME,
		Annotations: &mcp.Annotations{Audience: []mcp.Role{"assistant", "user"}},
	}, func(ctx context.Context, _ *mcp.ReadResourceRequest) (*mcp.ReadResourceResult, error) {
		hh, err := household.NewService(s.app).Bootstrap(ctx)
		if err != nil {
			return nil, safeError(err)
		}
		origin, err := history.NewService(s.app).HistoryOrigin(ctx)
		if err != nil {
			return nil, safeError(err)
		}
		payload := map[string]any{
			"instanceId":    instanceID,
			"appVersion":    version.Version,
			"mode":          mode,
			"now":           time.Now().UTC().Format(time.RFC3339),
			"household":     hh.Household,
			"directories":   []string{"list_members", "list_institutions", "list_groups", "list_accounts"},
			"historyOrigin": origin,
			"capabilities":  agentcapability.Features(set.Definitions()),
		}
		return jsonResourceResult(resourceURIContext, payload)
	})

	srv.AddResource(&mcp.Resource{
		URI:         resourceURICatalog,
		Name:        "catalog",
		Title:       "Ledger Account & Enum Catalog",
		Description: "Legal account type, balance-sheet role, tracking mode and enum combinations supported by this NestSaldo version.",
		MIMEType:    resourceJSONMIME,
		Annotations: &mcp.Annotations{Audience: []mcp.Role{"assistant"}},
	}, func(_ context.Context, _ *mcp.ReadResourceRequest) (*mcp.ReadResourceResult, error) {
		return jsonResourceResult(resourceURICatalog, catalog.NewService().Catalog())
	})

	srv.AddResource(&mcp.Resource{
		URI:         resourceURIOverviewCurrent,
		Name:        "overview_current",
		Title:       "Current Household Balance Sheet Summary",
		Description: "Compact current household assets, liabilities, net worth, valuation quality and missing-input count using exact decimal strings.",
		MIMEType:    resourceJSONMIME,
		Annotations: &mcp.Annotations{Audience: []mcp.Role{"assistant", "user"}},
	}, func(ctx context.Context, _ *mcp.ReadResourceRequest) (*mcp.ReadResourceResult, error) {
		value, err := portfolio.NewService(s.app).Overview(ctx, account.AccountFilterRequest{})
		if err != nil {
			return nil, safeError(err)
		}
		summary := overviewSummary{
			DisplayValuation:   value.DisplayValuation,
			Currency:           value.Currency,
			AccountCount:       value.AccountCount,
			Complete:           value.Complete,
			MissingInputsCount: len(value.MissingInputs),
			TotalsScope:        "household_default",
		}
		return jsonResourceResult(resourceURIOverviewCurrent, summary)
	})

	srv.AddResource(&mcp.Resource{
		URI:         resourceURIDataHealth,
		Name:        "data_health_summary",
		Title:       "Data Health Summary",
		Description: "Local valuation data health counters without provider requests. Call scan_data_health for paginated issue evidence.",
		MIMEType:    resourceJSONMIME,
		Annotations: &mcp.Annotations{Audience: []mcp.Role{"assistant", "user"}},
	}, func(ctx context.Context, _ *mcp.ReadResourceRequest) (*mcp.ReadResourceResult, error) {
		report, err := s.app.ScanMarketDataHealth(ctx)
		if err != nil {
			return nil, safeError(err)
		}
		dto := marketdata.HealthReportDTO(report)
		byKind := map[string]int{}
		for _, issue := range dto.Issues {
			if issue.Kind != "" {
				byKind[issue.Kind]++
			}
		}
		summary := map[string]any{
			"healthy":                 dto.Healthy,
			"incompleteSince":         dto.IncompleteSince,
			"coverageThrough":         dto.CoverageThrough,
			"lastFinalizedMarketDate": dto.LastFinalizedMarketDate,
			"issueCount":              dto.IssueCount,
			"executableCount":         dto.ExecutableCount,
			"prerequisiteCount":       dto.PrerequisiteCount,
			"snapshotDays":            dto.SnapshotDays,
			"issuesByKind":            byKind,
			"detailTool":              "scan_data_health",
		}
		return jsonResourceResult(resourceURIDataHealth, summary)
	})

	srv.AddResource(&mcp.Resource{
		URI:         resourceURIWealthReportsIdx,
		Name:        "wealth_reports_index",
		Title:       "Wealth Reports Index",
		Description: "Summary counts and up to 24 recent periods. Only saved reports include a resource URI. Use get_wealth_report with preview=true for an open period with closed days, or list_wealth_reports for filtering and paging.",
		MIMEType:    resourceJSONMIME,
		Annotations: &mcp.Annotations{Audience: []mcp.Role{"assistant", "user"}},
	}, func(ctx context.Context, _ *mcp.ReadResourceRequest) (*mcp.ReadResourceResult, error) {
		list, err := s.app.ListWealthReports(ctx, settings.WeekStartMonday)
		if err != nil {
			return nil, safeError(err)
		}
		summary := wealthReportListSummary{
			Timezone:      list.Timezone,
			Today:         list.Today,
			OriginDate:    list.OriginDate,
			HouseholdName: list.HouseholdName,
			BaseCurrency:  list.BaseCurrency,
			WeekStart:     settings.WeekStartMonday,
			TotalCount:    len(list.Rows),
		}
		for _, row := range list.Rows {
			switch {
			case row.Period.Preview:
				summary.PreviewCount++
			case row.Version == 0:
				summary.MissingCount++
			default:
				summary.GeneratedCount++
				if row.Stale {
					summary.StaleCount++
				}
			}
		}
		rows := list.Rows
		truncated := false
		if len(rows) > maxResourceWealthIndexRows {
			rows = rows[:maxResourceWealthIndexRows]
			truncated = true
		}
		summary.MatchedCount = len(rows)
		type wealthReportIndexEntry struct {
			application.WealthReportRow
			ResourceURI string `json:"resourceUri,omitempty"`
		}
		entries := make([]wealthReportIndexEntry, len(rows))
		for i, row := range rows {
			entries[i].WealthReportRow = row
			if row.Version > 0 && !row.Period.Preview {
				entries[i].ResourceURI = wealthReportResourceURI(row.Period.ID)
			}
		}
		return jsonResourceResult(resourceURIWealthReportsIdx, map[string]any{
			"summary":    summary,
			"periods":    entries,
			"truncated":  truncated,
			"detailTool": "list_wealth_reports",
		})
	})

	srv.AddResourceTemplate(&mcp.ResourceTemplate{
		URITemplate: resourceTemplateWealthRep,
		Name:        "wealth_report_summary",
		Title:       "Saved Wealth Report Summary",
		Description: "Read the latest saved version headline for one wealth report period ID from nestsaldo://wealth-reports/index or list_wealth_reports (accepts raw or percent-encoded period IDs). Call get_wealth_report for detailed sections or previews.",
		MIMEType:    resourceJSONMIME,
		Annotations: &mcp.Annotations{Audience: []mcp.Role{"assistant", "user"}},
	}, func(ctx context.Context, req *mcp.ReadResourceRequest) (*mcp.ReadResourceResult, error) {
		uri := req.Params.URI
		reportID, ok := extractWealthReportID(uri)
		if !ok {
			return nil, mcp.ResourceNotFoundError(uri)
		}
		detail, err := s.app.ReadWealthReport(ctx, reportID, 0)
		if err != nil {
			if isResourceMissingErr(err) || isInvalidReportPeriodErr(err) {
				return nil, mcp.ResourceNotFoundError(uri)
			}
			return nil, safeError(err)
		}
		payload := map[string]any{
			"policy":        detail.Policy,
			"period":        detail.Period,
			"householdName": detail.HouseholdName,
			"timezone":      detail.Timezone,
			"version":       detail.Version,
			"versions":      detail.Versions,
			"stale":         detail.Stale,
			"staleReason":   detail.StaleReason,
			"household": map[string]any{
				"currency":   detail.Balances.Household.Currency,
				"opening":    detail.Balances.Household.Opening,
				"closing":    detail.Balances.Household.Closing,
				"change":     detail.Balances.Household.Change,
				"growthRate": detail.Balances.Household.GrowthRate,
			},
			"analysisStatus":   detail.Analysis.Status,
			"income":           detail.Analysis.Income,
			"expenses":         detail.Analysis.Expenses,
			"savings":          detail.Analysis.Savings,
			"savingsRate":      detail.Analysis.SavingsRate,
			"investmentReturn": detail.Analysis.InvestmentReturn,
			"returnRate":       detail.Analysis.ReturnRate,
			"detailTool":       "get_wealth_report",
		}
		return jsonResourceResult(uri, payload)
	})

	srv.AddResourceTemplate(&mcp.ResourceTemplate{
		URITemplate: resourceTemplateAccount,
		Name:        "account_valuation",
		Title:       "Account Valuation Summary",
		Description: "Read compact metadata and current valuation for a single account UUID. Call get_account_valuations for holdings breakdown and evidence.",
		MIMEType:    resourceJSONMIME,
		Annotations: &mcp.Annotations{Audience: []mcp.Role{"assistant", "user"}},
	}, func(ctx context.Context, req *mcp.ReadResourceRequest) (*mcp.ReadResourceResult, error) {
		uri := req.Params.URI
		rawID, ok := extractTemplateParam(uri, "nestsaldo://accounts/")
		if !ok {
			return nil, mcp.ResourceNotFoundError(uri)
		}
		accountID, err := domain.ParseAccountID(rawID)
		if err != nil {
			return nil, mcp.ResourceNotFoundError(uri)
		}
		detail, err := s.app.ReadAccountDetail(ctx, accountID)
		if err != nil {
			if isResourceMissingErr(err) {
				return nil, mcp.ResourceNotFoundError(uri)
			}
			return nil, safeError(err)
		}
		record := wire.FromAccountRecord(detail.Record)
		payload := map[string]any{
			"account":         record.Account,
			"institution":     record.InstitutionName,
			"group":           record.GroupName,
			"displayValue":    nil,
			"baseValue":       nil,
			"complete":        false,
			"missingCount":    0,
			"componentsCount": 0,
			"detailTool":      "get_account_valuations",
		}
		if detail.Valuation != nil {
			v := wire.FromAccountValuation(*detail.Valuation)
			payload["account"] = v.Account
			payload["institution"] = v.InstitutionName
			payload["group"] = v.GroupName
			payload["displayValue"] = v.DisplayValue
			payload["baseValue"] = v.BaseValue
			payload["complete"] = v.Complete
			payload["missingCount"] = len(v.MissingInputs)
			payload["componentsCount"] = len(v.Components)
		} else {
			payload["archived"] = detail.Record.Account.ArchivedAt != nil
			if record.LatestValue != nil {
				payload["latestValue"] = record.LatestValue
			}
			if len(detail.CashBalances) > 0 {
				payload["cashBalances"] = wire.FromAccountCashValues(detail.CashBalances)
			}
		}
		return jsonResourceResult(uri, payload)
	})
}

func promptArgs(req *mcp.GetPromptRequest) map[string]string {
	if req == nil || req.Params == nil || req.Params.Arguments == nil {
		return map[string]string{}
	}
	return req.Params.Arguments
}

func promptResult(description, text string) *mcp.GetPromptResult {
	return &mcp.GetPromptResult{
		Description: description,
		Messages: []*mcp.PromptMessage{
			{
				Role:    "user",
				Content: &mcp.TextContent{Text: text},
			},
		},
	}
}

func jsonResourceResult(uri string, payload any) (*mcp.ReadResourceResult, error) {
	encoded, err := jsoncodec.Marshal(payload)
	if err != nil {
		return nil, safeError(err)
	}
	return &mcp.ReadResourceResult{
		Contents: []*mcp.ResourceContents{
			{
				URI:      uri,
				MIMEType: resourceJSONMIME,
				Text:     string(encoded),
			},
		},
	}, nil
}

func wealthReportResourceURI(id string) string {
	return "nestsaldo://wealth-reports/" + id
}

func extractWealthReportID(uri string) (string, bool) {
	const prefix = "nestsaldo://wealth-reports/"
	if !strings.HasPrefix(uri, prefix) {
		return "", false
	}
	raw := strings.TrimPrefix(uri, prefix)
	if raw == "" || strings.ContainsAny(raw, "?#\\") {
		return "", false
	}
	decoded, err := url.PathUnescape(raw)
	if err != nil || decoded == "" || strings.Contains(decoded, "..") || strings.Contains(decoded, "\\") {
		return "", false
	}
	parts := strings.Split(decoded, "/")
	if len(parts) != 4 {
		return "", false
	}
	kind, start, end, weekStart := parts[0], parts[1], parts[2], parts[3]
	switch kind {
	case "week":
		if weekStart != settings.WeekStartMonday && weekStart != settings.WeekStartSunday {
			return "", false
		}
	case "month", "quarter", "year":
		if weekStart != "" {
			return "", false
		}
	default:
		return "", false
	}
	if !civilDatePattern.MatchString(start) || !civilDatePattern.MatchString(end) {
		return "", false
	}
	if _, err := time.Parse(time.DateOnly, start); err != nil {
		return "", false
	}
	if _, err := time.Parse(time.DateOnly, end); err != nil {
		return "", false
	}
	return decoded, true
}

func extractTemplateParam(uri, prefix string) (string, bool) {
	if !strings.HasPrefix(uri, prefix) {
		return "", false
	}
	raw := strings.TrimPrefix(uri, prefix)
	if raw == "" || strings.Contains(raw, "/") || strings.Contains(raw, "?") || strings.Contains(raw, "#") {
		return "", false
	}
	decoded, err := url.PathUnescape(raw)
	if err != nil || decoded == "" || strings.Contains(decoded, "/") || strings.Contains(decoded, "..") {
		return "", false
	}
	return decoded, true
}

func optionalDateArg(args map[string]string, key string) (string, error) {
	value := strings.TrimSpace(args[key])
	if value == "" {
		return "", nil
	}
	if !civilDatePattern.MatchString(value) {
		return "", fail("validation", key+" must be YYYY-MM-DD")
	}
	if _, err := time.Parse("2006-01-02", value); err != nil {
		return "", fail("validation", key+" must be a valid YYYY-MM-DD date")
	}
	return value, nil
}

func optionalMonthArg(args map[string]string, key string) (string, error) {
	value := strings.TrimSpace(args[key])
	if value == "" {
		return "", nil
	}
	if !yearMonthPattern.MatchString(value) {
		return "", fail("validation", key+" must be YYYY-MM")
	}
	if _, err := time.Parse("2006-01", value); err != nil {
		return "", fail("validation", key+" must be a valid YYYY-MM month")
	}
	return value, nil
}

func optionalCurrencyArg(args map[string]string, key string) (string, error) {
	value := strings.ToUpper(strings.TrimSpace(args[key]))
	if value == "" {
		return "", nil
	}
	if !currencyPattern.MatchString(value) {
		return "", fail("validation", key+" must be a 3-letter ISO 4217 currency code")
	}
	return value, nil
}

func fallbackText(value, fallback string) string {
	if value == "" {
		return fallback
	}
	return value
}

func isResourceMissingErr(err error) bool {
	var domainErr *domain.Error
	if errors.As(err, &domainErr) && domainErr.Code == domain.ErrNotFound {
		return true
	}
	lower := strings.ToLower(err.Error())
	return strings.Contains(lower, "not found") || strings.Contains(lower, "does not exist")
}

func isInvalidReportPeriodErr(err error) bool {
	var domainErr *domain.Error
	return errors.As(err, &domainErr) && domainErr.Code == domain.ErrValidation && domainErr.Field == "period"
}
