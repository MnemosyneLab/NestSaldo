package mcpserver

import (
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/jsoncodec"
	"github.com/google/jsonschema-go/jsonschema"
)

// Exclude fields the handler rejects for every kind while keeping explicit
// properties intact so strict JSON Schema / OpenAPI tool converters see every
// command field directly. The kind oneOf stays a compact list of required names
// and per-kind propertyNames patterns rather than copying every field schema.
func slimLedgerCommandSchema(s *jsonschema.Schema) {
	if s == nil || s.Properties == nil {
		return
	}
	for _, name := range []string{"added", "mutationId", "newValue", "newValueCurrency", "reconciliationLink"} {
		delete(s.Properties, name)
	}
}

// productOperationInputSchema publishes terms, policy and settle once. The
// kind oneOf names the required payload and does not copy those objects.
// The kind sentence stays in the tool description.
func productOperationInputSchema() *jsonschema.Schema {
	s, err := jsonschema.For[ProductOperationInput](nil)
	if err != nil {
		panic(err)
	}
	terms := nested(s, "open", "terms")
	policy := nested(s, "open", "policy")
	settle := nested(s, "renew", "settle")
	sameObject(terms, nested(s, "recordExisting", "terms"))
	sameObject(terms, nested(s, "renew", "terms"))
	sameObject(policy, nested(s, "recordExisting", "policy"))
	sameObject(policy, nested(s, "renew", "policy"))
	sameObject(settle, nested(s, "settle"))
	s.Defs = map[string]*jsonschema.Schema{
		"productPolicy": policy,
		"productSettle": settle,
		"productTerms":  terms,
	}
	for _, parent := range []string{"open", "recordExisting", "renew"} {
		props := s.Properties[parent].Properties
		props["terms"] = schemaRef("productTerms")
		props["policy"] = schemaRef("productPolicy")
	}
	s.Properties["renew"].Properties["settle"] = schemaRef("productSettle")
	s.Properties["settle"] = schemaRef("productSettle")
	productTermsSchema(terms, true)
	productPolicySchema(policy, true)
	productTimeSchema(s.Properties["open"])
	productTimeSchema(s.Properties["receiveInterest"])
	productTimeSchema(settle)
	s.OneOf = productKindOneOf()
	return s
}

func schemaRef(name string) *jsonschema.Schema {
	return &jsonschema.Schema{Ref: "#/$defs/" + name}
}

func nested(root *jsonschema.Schema, path ...string) *jsonschema.Schema {
	s := root
	for _, name := range path {
		if s == nil || s.Properties == nil || s.Properties[name] == nil {
			panic("product operation schema missing " + name)
		}
		s = s.Properties[name]
	}
	return s
}

func sameObject(a, b *jsonschema.Schema) {
	if canonicalObject(a) != canonicalObject(b) {
		panic("product operation schema shared object diverged")
	}
}

func canonicalObject(s *jsonschema.Schema) string {
	copy := *s
	copy.Type = "object"
	copy.Types = nil
	raw, err := jsoncodec.Marshal(&copy)
	if err != nil {
		panic(err)
	}
	return string(raw)
}

func productKindOneOf() []*jsonschema.Schema {
	kinds := []struct{ kind, field string }{
		{"open", "open"},
		{"record_existing", "recordExisting"},
		{"receive_interest", "receiveInterest"},
		{"settle", "settle"},
		{"renew", "renew"},
		{"undo", "undo"},
	}
	out := make([]*jsonschema.Schema, 0, len(kinds))
	for _, kind := range kinds {
		props := map[string]*jsonschema.Schema{"kind": {Enum: []any{kind.kind}}}
		for _, other := range kinds {
			if other.field != kind.field {
				// An empty Not publishes as false, so the other payload key is
				// rejected without copying its fields.
				props[other.field] = &jsonschema.Schema{Not: &jsonschema.Schema{}}
			}
		}
		out = append(out, &jsonschema.Schema{Properties: props, Required: []string{"kind", kind.field}})
	}
	return out
}
