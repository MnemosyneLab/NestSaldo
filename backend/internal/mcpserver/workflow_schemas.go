package mcpserver

import (
	"strings"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/agentcapability"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/history"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/google/jsonschema-go/jsonschema"
)

// Publish common structural dependencies before business validation. Decimal,
// date, identity, permission, source, and CAS validation remain authoritative.
func workflowSchema[I any](name string) *jsonschema.Schema {
	switch name {
	case "create_investment_review_rule", "update_investment_review_rule", "preview_investment_review_rule",
		"list_activities", "preview_batch", "preview_correction", "preview_reconciliation", "preview_product_terms",
		"get_data_repair_job", "get_market_data", "generate_wealth_report",
		"create_institution", "update_member", "update_institution", "update_group", "update_account", "update_instrument",
		"set_fx_source", "import_market_data":
	default:
		return nil
	}
	s := scaleReadSchema[I](name)
	if s == nil {
		var err error
		s, err = jsonschema.For[I](&jsonschema.ForOptions{TypeSchemas: agentcapability.PatchTypeSchemas()})
		if err != nil {
			panic(err)
		}
	}
	switch name {
	case "create_investment_review_rule", "update_investment_review_rule":
		addReviewRuleSchema(s, s.Properties["input"].Properties)
	case "preview_investment_review_rule":
		addReviewRuleSchema(s, s.Properties)
		low, high := float64(0), float64(100)
		s.Properties["limit"].Minimum = &low
		s.Properties["limit"].Maximum = &high
	case "list_activities":
		s.DependentRequired = map[string][]string{
			"afterEffectiveAt": {"afterCreatedAt", "afterId"}, "afterCreatedAt": {"afterEffectiveAt", "afterId"}, "afterId": {"afterEffectiveAt", "afterCreatedAt"},
		}
		low, high := float64(0), float64(100)
		s.Properties["limit"].Minimum = &low
		s.Properties["limit"].Maximum = &high
	case "get_data_repair_job":
		setSchemaEnum(s.Properties["view"], []string{"progress", "evidence"})
	case "get_market_data":
		s.Properties["targets"].Items.OneOf = []*jsonschema.Schema{
			{Required: []string{"instrumentId"}, Not: &jsonschema.Schema{AnyOf: []*jsonschema.Schema{{Required: []string{"baseCurrency"}}, {Required: []string{"quoteCurrency"}}}}},
			{Required: []string{"baseCurrency", "quoteCurrency"}, Not: &jsonschema.Schema{Required: []string{"instrumentId"}}},
		}
		s.DependentRequired = map[string][]string{"fromDate": {"toDate"}, "toDate": {"fromDate"}}
		s.Not = &jsonschema.Schema{Required: []string{"range", "fromDate"}}
		s.If = &jsonschema.Schema{Properties: map[string]*jsonschema.Schema{"historyLayout": {Enum: []any{"records"}}}, Required: []string{"historyLayout"}}
		s.Then = &jsonschema.Schema{Properties: map[string]*jsonschema.Schema{"view": {Enum: []any{"history"}}}, Required: []string{"view"}}
		batchOnly := func() *jsonschema.Schema {
			return schemaAnyRequired("targets", "view", "range", "fromDate", "toDate", "historyLayout", "sourceFilter", "sort", "historySort", "limit")
		}
		s.OneOf = []*jsonschema.Schema{
			{Required: []string{"instrumentId"}, Not: &jsonschema.Schema{AnyOf: []*jsonschema.Schema{schemaAnyRequired("baseCurrency", "quoteCurrency"), batchOnly()}}},
			{Required: []string{"baseCurrency", "quoteCurrency"}, Not: &jsonschema.Schema{AnyOf: []*jsonschema.Schema{schemaAnyRequired("instrumentId"), batchOnly()}}},
			{Required: []string{"targets"}, Not: schemaAnyRequired("instrumentId", "baseCurrency", "quoteCurrency")},
		}
	case "preview_product_terms":
		productTermsSchema(s.Properties["terms"], false)
		productPolicySchema(s.Properties["policy"], true)
	case "preview_correction":
		setSchemaEnum(s.Properties["action"], []string{"fix", "undo"})
		s.OneOf = []*jsonschema.Schema{{Properties: map[string]*jsonschema.Schema{"action": {Enum: []any{"fix"}}}, Required: []string{"replacement"}}, {Properties: map[string]*jsonschema.Schema{"action": {Enum: []any{"undo"}}}, Not: &jsonschema.Schema{Required: []string{"replacement"}}}}
		addLedgerSchema(s.Properties["replacement"], true)
		slimLedgerCommandSchema(s.Properties["replacement"])
	case "preview_batch":
		commands := s.Properties["commands"]
		commands.Type, commands.Types = "array", nil
		min, max := 1, 100
		commands.MinItems, commands.MaxItems = &min, &max
		item := commands.Items
		addLedgerSchema(item, false)
		slimLedgerCommandSchema(item)
	case "preview_reconciliation":
		targets := s.Properties["targets"]
		targets.Type, targets.Types = "array", nil
		min, max := 1, 100
		targets.MinItems, targets.MaxItems = &min, &max
	case "generate_wealth_report":
		input := s.Properties["input"]
		minLen := 1
		if id := input.Properties["id"]; id != nil {
			id.MinLength = &minLen
		}
		if ids := input.Properties["ids"]; ids != nil {
			ids.Type, ids.Types = "array", nil
			min, max := 1, maxWealthReportBatchSize
			ids.MinItems, ids.MaxItems = &min, &max
			if ids.Items != nil {
				ids.Items.MinLength = &minLen
			}
		}
		input.OneOf = []*jsonschema.Schema{
			{Required: []string{"id"}, Not: &jsonschema.Schema{Required: []string{"ids"}}},
			{Required: []string{"ids"}, Not: &jsonschema.Schema{Required: []string{"id"}}},
		}
	case "create_institution":
		types := make([]string, 0, len(domain.AllInstitutionTypes()))
		for _, t := range domain.AllInstitutionTypes() {
			types = append(types, string(t))
		}
		setSchemaEnum(s.Properties["input"].Properties["institutionType"], types)
	case "update_member", "update_institution", "update_group":
		minProps := 2
		s.Properties["input"].MinProperties = &minProps
	case "update_account", "update_instrument":
		minProps := 1
		s.Properties["input"].Properties["changes"].MinProperties = &minProps
	case "set_fx_source":
		setSchemaEnum(s.Properties["input"].Properties["source"], []string{"agent", "manual", "provider"})
	case "import_market_data":
		items := s.Properties["input"].Properties["items"]
		items.Type, items.Types = "array", nil
		min, max := 1, 100
		items.MinItems, items.MaxItems = &min, &max
		if items.Items != nil {
			setSchemaEnum(items.Items.Properties["operation"], []string{string(domain.AgentQuoteAppend), string(domain.AgentQuoteCorrect), string(domain.AgentQuoteRetract)})
			setSchemaEnum(items.Items.Properties["kind"], []string{"latest", "close", "nav", "closed", "daily_reference"})
		}
	}
	return s
}

func addLedgerSchema(item *jsonschema.Schema, correction bool) {
	variants := []struct {
		kind     string
		required []string
	}{
		{"position_import", []string{"accountId", "instrumentId", "quantity", "unitCost", "currency"}},
		{"money_added", []string{"accountId", "amount", "currency", "reason"}},
		{"money_removed", []string{"accountId", "amount", "currency", "reason"}},
		{"cash_dividend", []string{"holdingId", "amount", "currency"}},
		{"cash_transfer", []string{"fromAccountId", "toAccountId", "sent", "sentCurrency", "received", "receivedCurrency"}},
		{"fx_conversion", []string{"accountId", "sold", "soldCurrency", "bought", "boughtCurrency"}},
		{"position_transfer", []string{"fromHoldingId", "quantity"}},
		{"trade", []string{"settlementAccountId", "instrumentId", "side", "quantity", "gross", "grossCurrency"}},
		{"debt_draw", []string{"debtAccountId", "cashAccountId", "principal", "principalCurrency"}},
		{"card_overpayment_return", []string{"debtAccountId", "cashAccountId", "principal", "principalCurrency"}},
		{"debt_payment", []string{"debtAccountId", "cashAccountId", "principal", "principalCurrency"}},
	}
	item.Required = []string{"kind"}
	for _, v := range variants {
		branch := &jsonschema.Schema{Properties: map[string]*jsonschema.Schema{"kind": {Enum: []any{v.kind}}}, Required: v.required}
		if correction && v.kind == "position_import" {
			continue
		}
		if correction && v.kind == "trade" {
			branch.Required = append(branch.Required, "holdingId")
		}
		allowed := strings.Fields("kind note " + ledgerFields[history.ChangeCommandKind(v.kind)])
		if !correction {
			allowed = append(allowed, "effective(?:At|Local(?:Date|Time))")
		}
		// The outer schema enumerates every field name. A compact pattern
		// restricts those known names for this particular command.
		branch.PropertyNames = &jsonschema.Schema{Pattern: "^(?:" + strings.Join(allowed, "|") + ")$"}
		if v.kind == "position_transfer" {
			branch.OneOf = []*jsonschema.Schema{{Required: []string{"toHoldingId"}}, {Required: []string{"toAccountId"}}}
		}
		item.OneOf = append(item.OneOf, branch)
	}
	// The ledger adapter treats absent and empty optional charges alike. It
	// does not trim charges here; decimal/currency parsing remains authoritative.
	for _, pair := range [][2]string{{"fee", "feeCurrency"}, {"interestOrFee", "interestOrFeeCurrency"}, {"effectiveLocalDate", "effectiveLocalTime"}} {
		blank := &jsonschema.Schema{Enum: []any{""}}
		if pair[0] == "effectiveLocalDate" {
			if correction {
				continue // Corrections forbid every time field in the kind branch.
			}
			blank = &jsonschema.Schema{Pattern: blankTrimmedString().Pattern}
		}
		item.AllOf = append(item.AllOf, &jsonschema.Schema{
			If:   &jsonschema.Schema{Properties: map[string]*jsonschema.Schema{pair[0]: blank}},
			Then: &jsonschema.Schema{Properties: map[string]*jsonschema.Schema{pair[1]: blank.CloneSchemas()}},
			Else: nonemptyLedgerField(pair[1], pair[0] == "effectiveLocalDate"),
		})
	}
	// Unlike the shared UI adapter's default, agent money movements require an
	// explicit reason so an omitted classification cannot silently become other.
	reasons := []string{}
	for _, reason := range []domain.ActivityReason{domain.ReasonIncome, domain.ReasonContribution, domain.ReasonGift, domain.ReasonOther, domain.ReasonExpense, domain.ReasonCardPurchase, domain.ReasonCardRefund, domain.ReasonFee, domain.ReasonTax, domain.ReasonReconciliation, domain.ReasonPrincipal, domain.ReasonInterest} {
		reasons = append(reasons, string(reason))
	}
	setSchemaEnum(item.Properties["reason"], reasons)
	setSchemaEnum(item.Properties["side"], []string{"buy", "sell"})
	if !correction {
		item.Not = &jsonschema.Schema{AllOf: []*jsonschema.Schema{
			nonemptyLedgerField("effectiveAt", true),
			nonemptyLedgerField("effectiveLocalDate", true),
		}}
	}
}

// Time normalization uses strings.TrimSpace before selecting a time source.
// Charge pairing instead uses literal emptiness, matching validateChangeRequest.
// The enclosing command schema already enforces string types.
func nonemptyLedgerField(name string, trimmed bool) *jsonschema.Schema {
	value := &jsonschema.Schema{MinLength: intPointer(1)}
	if trimmed {
		value = &jsonschema.Schema{Not: &jsonschema.Schema{Pattern: blankTrimmedString().Pattern}}
	}
	return &jsonschema.Schema{Required: []string{name}, Properties: map[string]*jsonschema.Schema{name: value}}
}
