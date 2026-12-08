package mcpserver

import (
	"context"
	_ "embed"
	"encoding/json"
	"strings"
	"unicode"

	"golang.org/x/text/cases"
	"golang.org/x/text/unicode/norm"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/jsoncodec"
)

//go:embed icon_choices_generated.json
var iconChoicesData []byte

type iconChoice struct {
	IconKey  string   `json:"iconKey"`
	Label    string   `json:"label"`
	Category string   `json:"category"`
	Aliases  []string `json:"aliases,omitempty"`
	Kinds    []string `json:"kinds"`
}
type IconChoicesInput struct {
	EntityKind string `json:"entityKind" jsonschema:"Required: member, institution, group, account or instrument"`
	Query      string `json:"query,omitempty" jsonschema:"Optional key, name or alias search"`
	Limit      int    `json:"limit,omitempty"`
}

// Match the native picker's compatibility, case and diacritic folding while
// ignoring whitespace, hyphens and underscores. This is scoped to icon search.
func foldIconSearch(value string) string {
	value = cases.Fold().String(norm.NFKD.String(value))
	return strings.Map(func(r rune) rune {
		if unicode.Is(unicode.Mn, r) || unicode.IsSpace(r) || r == '-' || r == '_' {
			return -1
		}
		return r
	}, value)
}

func (s *Service) listIconChoices(ctx context.Context, generation uint64, in IconChoicesInput) (ReadEnvelope, error) {
	switch in.EntityKind {
	case "member", "institution", "group", "account", "instrument":
	default:
		return ReadEnvelope{}, fail("validation", "entityKind must be member, institution, group, account or instrument")
	}
	var catalog []iconChoice
	if err := jsoncodec.Unmarshal(iconChoicesData, &catalog); err != nil {
		return ReadEnvelope{}, err
	}
	choices := make([]map[string]string, 0)
	emptyQuery := strings.TrimSpace(in.Query) == ""
	needle := foldIconSearch(in.Query)
	for _, choice := range catalog {
		allowed := false
		for _, kind := range choice.Kinds {
			if kind == in.EntityKind {
				allowed = true
				break
			}
		}
		if !allowed {
			continue
		}
		values := append([]string{choice.IconKey, choice.Label}, choice.Aliases...)
		if !emptyQuery {
			matched := false
			if needle != "" {
				for _, value := range values {
					if strings.Contains(foldIconSearch(value), needle) {
						matched = true
						break
					}
				}
			}
			if !matched {
				continue
			}
		}
		choices = append(choices, map[string]string{"iconKey": choice.IconKey, "label": choice.Label, "category": choice.Category})
	}
	return s.buildRead(ctx, generation, in.Limit, func(context.Context) (readCapture, error) {
		rows, err := readRows(choices)
		return readCapture{Kind: "icon_choices", Query: in, Summary: map[string]any{"section": "iconChoices", "matchedCount": len(choices), "entityKind": in.EntityKind}, Sections: map[string][]json.RawMessage{"iconChoices": rows}}, err
	})
}
