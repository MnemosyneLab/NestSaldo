package mcpserver

import (
	"context"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/jsoncodec"
	"github.com/google/uuid"
	"github.com/modelcontextprotocol/go-sdk/mcp"
	"os/exec"
	"reflect"
	"strings"
	"testing"
)

func TestIconChoicesCatalogMatchesPickerAndValidators(t *testing.T) {
	cmd := exec.Command("python3", "../../../scripts/generate/icon-choices.py", "--check")
	if out, err := cmd.CombinedOutput(); err != nil {
		t.Fatalf("catalog drift: %s %v", out, err)
	}
	var choices []iconChoice
	if err := jsoncodec.Unmarshal(iconChoicesData, &choices); err != nil {
		t.Fatal(err)
	}
	for i, c := range choices {
		if c.Label == "" || c.Category == "" || (i > 0 && choices[i-1].IconKey >= c.IconKey) {
			t.Fatalf("bad choice %+v", c)
		}
		for _, kind := range c.Kinds {
			if strings.HasPrefix(c.IconKey, "member-avatar-") && kind != "member" {
				t.Fatalf("avatar leaked to %s", kind)
			}
			err := domain.ValidateIconKey(c.IconKey)
			if kind == "member" {
				err = domain.ValidateMemberIconKey(c.IconKey)
			}
			if err != nil {
				t.Fatalf("%s %s: %v", kind, c.IconKey, err)
			}
		}
	}
}
func TestIconChoicesMCP(t *testing.T) {
	for _, mode := range []string{ReadOnly, ReadWrite} {
		t.Run(mode, func(t *testing.T) {
			s, app, _ := fixture(t)
			if _, err := s.Enable(mode); err != nil {
				t.Fatal(err)
			}
			c := connect(t, s)
			before, err := app.ListMembers(t.Context(), false)
			if err != nil {
				t.Fatal(err)
			}
			for _, q := range []struct{ kind, query, key string }{{"institution", "moomoo", "institution-logo:moomoo"}, {"institution", "微信支付", "institution-logo:wechat-pay"}, {"member", "avatar-24", "member-avatar-24"}, {"member", "头像24", "member-avatar-24"}, {"member", "avatar24", "member-avatar-24"}, {"member", "baby", "member-avatar-01"}, {"member", "爷爷", "member-avatar-20"}, {"institution", "ZA-Bank", "institution-logo:za"}, {"institution", "MoomooSG", "institution-logo:moomoo"}, {"institution", "ＭＯＯＭＯＯＳＧ", "institution-logo:moomoo"}, {"institution", "MóomooSG", "institution-logo:moomoo"}, {"institution", "institution-logo:moomoo", "institution-logo:moomoo"}} {
				cap := scaleCapture(t, c, "list_icon_choices", map[string]any{"entityKind": q.kind, "query": q.query})
				rows := scaleSection(t, c, cap, "iconChoices")
				found := false
				for _, r := range rows {
					if r.(map[string]any)["iconKey"] == q.key {
						found = true
					}
				}
				if !found {
					t.Fatalf("missing %s: %v", q.key, rows)
				}
			}
			for _, query := range []string{"-", "_ - _", "－＿"} {
				empty := scaleCapture(t, c, "list_icon_choices", map[string]any{"entityKind": "institution", "query": query})
				if got := scaleSection(t, c, empty, "iconChoices"); len(got) != 0 {
					t.Fatalf("separator query %q returned %d rows", query, len(got))
				}
			}
			whitespace := scaleCapture(t, c, "list_icon_choices", map[string]any{"entityKind": "institution", "query": " \t ", "limit": 1})
			if got := scaleSection(t, c, whitespace, "iconChoices"); len(got) < 100 {
				t.Fatalf("whitespace query returned %d", len(got))
			}
			cap := scaleCapture(t, c, "list_icon_choices", map[string]any{"entityKind": "institution", "limit": 1})
			rows := scaleSection(t, c, cap, "iconChoices")
			if len(rows) < 100 {
				t.Fatalf("paging lost choices: %d", len(rows))
			}
			call(t, c, "list_icon_choices", map[string]any{"entityKind": "invalid"}, true)
			after, err := app.ListMembers(t.Context(), false)
			if err != nil || !reflect.DeepEqual(after, before) {
				t.Fatal("read changed members")
			}
			if mode == ReadOnly {
				_, err := c.CallTool(context.Background(), &mcp.CallToolParams{Name: "create_member", Arguments: map[string]any{"operationId": uuid.NewString(), "input": map[string]any{"name": "No write"}}})
				if err == nil {
					t.Fatal("read-only write was not rejected")
				}
				return
			}
			member := mutate(t, c, "create_member", map[string]any{"name": "Synthetic member", "iconKey": "member-avatar-01"})
			id := member["id"].(string)
			mutate(t, c, "update_member", map[string]any{"id": id, "iconKey": "member-avatar-24"})
			kept := mutate(t, c, "update_member", map[string]any{"id": id, "name": "Renamed member"})
			if kept["iconKey"] != "member-avatar-24" {
				t.Fatal(kept)
			}
			inst := mutate(t, c, "create_institution", map[string]any{"name": "Synthetic bank", "institutionType": "bank", "iconKey": "institution-logo:moomoo"})
			iid := inst["id"].(string)
			mutate(t, c, "update_institution", map[string]any{"id": iid, "iconKey": "institution-logo:wechat-pay"})
			for _, pair := range []struct{ section, id, key string }{{"members", id, "member-avatar-24"}, {"institutions", iid, "institution-logo:wechat-pay"}} {
				capture := scaleCapture(t, c, "list_"+pair.section, map[string]any{})
				detail := scaleCapture(t, c, "get_read_item", map[string]any{"captureId": capture["captureId"], "section": pair.section, "id": pair.id})
				if detail["summary"].(map[string]any)["iconKey"] != pair.key {
					t.Fatalf("detail: %v", detail)
				}
			}
			for _, bad := range []string{"member-avatar-01", "not-an-icon"} {
				call(t, c, "update_institution", map[string]any{"operationId": uuid.NewString(), "input": map[string]any{"id": iid, "name": "Changed", "iconKey": bad}}, true)
			}
			unchanged := scaleCapture(t, c, "list_institutions", map[string]any{})
			detail := scaleCapture(t, c, "get_read_item", map[string]any{"captureId": unchanged["captureId"], "section": "institutions", "id": iid})
			if item := detail["summary"].(map[string]any); item["name"] != "Synthetic bank" || item["iconKey"] != "institution-logo:wechat-pay" {
				t.Fatalf("invalid write changed state: %v", item)
			}
			got := mutate(t, c, "update_institution", map[string]any{"id": iid, "name": "Renamed"})
			if got["iconKey"] != "institution-logo:wechat-pay" {
				t.Fatal(got)
			}
		})
	}
}
