package mcpserver

import (
	"context"
	_ "embed"
	"encoding/json"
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
		if !matches(in.Query, values...) {
			continue
		}
		choices = append(choices, map[string]string{"iconKey": choice.IconKey, "label": choice.Label, "category": choice.Category})
	}
	return s.buildRead(ctx, generation, in.Limit, func(context.Context) (readCapture, error) {
		rows, err := readRows(choices)
		return readCapture{Kind: "icon_choices", Query: in, Summary: map[string]any{"section": "iconChoices", "matchedCount": len(choices), "entityKind": in.EntityKind}, Sections: map[string][]json.RawMessage{"iconChoices": rows}}, err
	})
}
