package main

import (
	"slices"
	"strings"
	"testing"

	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/apitest"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/wire"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/domain"
)

func TestDirectoryMemberAvatarsAreScopedAndEditable(t *testing.T) {
	app := apitest.NewService(t)
	if err := app.CompleteOnboarding(t.Context(), application.OnboardingInput{
		HouseholdName: "Avatar QA", BaseCurrency: "USD", MemberNames: []string{"Owner"},
	}); err != nil {
		t.Fatal(err)
	}
	for _, kind := range []directoryKind{directoryMember, directoryInstitution, directoryGroup} {
		page, err := listDirectory(app, kind, false)
		if err != nil {
			t.Fatal(err)
		}
		var avatars []string
		for _, icon := range page.Icons {
			if strings.HasPrefix(icon, "member-avatar-") {
				avatars = append(avatars, icon)
			}
		}
		if kind == directoryMember {
			if len(avatars) != 24 || !slices.Equal(avatars, domain.SupportedMemberAvatarKeys()) ||
				avatars[0] != "member-avatar-01" || avatars[23] != "member-avatar-24" {
				t.Fatalf("member avatars = %q", avatars)
			}
		} else if len(avatars) != 0 {
			t.Fatalf("directory category %d includes member avatars: %q", kind, avatars)
		}
	}

	first, last := "member-avatar-01", "member-avatar-24"
	created, err := createDirectory(app, directoryMember, "New member", first, "")
	if err != nil || created.(wire.MemberDTO).IconKey != first {
		t.Fatalf("create with avatar: %+v, %v", created, err)
	}
	id := created.(wire.MemberDTO).ID
	edited, err := editDirectory(app, directoryMember, id, application.DirectoryEdit{IconKey: &last})
	if err != nil || edited.(wire.MemberDTO).IconKey != last {
		t.Fatalf("edit with avatar: %+v, %v", edited, err)
	}
	for _, invalid := range []string{"member-avatar-00", "member-avatar-25", "member-avatar-1"} {
		if _, err := editDirectory(app, directoryMember, id, application.DirectoryEdit{IconKey: &invalid}); err == nil {
			t.Fatalf("accepted unknown avatar %q", invalid)
		}
	}
	if _, err := createDirectory(app, directoryInstitution, "Institution", last, "bank"); err == nil {
		t.Fatal("accepted member avatar on an institution")
	}
	page, err := listDirectory(app, directoryMember, false)
	if err != nil {
		t.Fatal(err)
	}
	members := page.Entries.([]wire.MemberDTO)
	if len(members) != 2 || members[0].IconKey != "user" || members[1].IconKey != last {
		t.Fatalf("persisted default and edited member icons: %+v", members)
	}
}
