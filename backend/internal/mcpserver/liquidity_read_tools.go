package mcpserver

import "github.com/google/uuid"

type ReadSort struct {
	Field     string `json:"field,omitempty"`
	Direction string `json:"direction,omitempty"`
}

func hasString(values []string, v string) bool {
	if len(values) == 0 {
		return true
	}
	for _, x := range values {
		if x == v {
			return true
		}
	}
	return false
}
func validateReadValues(values []string, allowed []string, ids bool) error {
	if len(values) > 100 {
		return fail("validation", "filter arrays support at most 100 values")
	}
	for i, v := range values {
		if v == "" || (ids && uuid.Validate(v) != nil) || (allowed != nil && !hasString(allowed, v)) {
			return fail("validation", "invalid filter value; inspect tool schema")
		}
		if ids {
			parsed, _ := uuid.Parse(v)
			values[i] = parsed.String()
		}
	}
	return nil
}
func validateReadSort(s *ReadSort, fields []string, field, direction string) error {
	if s.Field == "" {
		s.Field = field
	}
	if s.Direction == "" {
		s.Direction = direction
	}
	if !hasString(fields, s.Field) || (s.Direction != "asc" && s.Direction != "desc") {
		return fail("validation", "invalid sort field or direction")
	}
	return nil
}
