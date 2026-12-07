package main

/*
#include "NestSaldoDirectory.h"
*/
import "C"

import (
	"context"
	"slices"
	"strings"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/directory"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/wire"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
)

type directoryKind uint8

const (
	directoryMember      directoryKind = C.NESTSALDO_DIRECTORY_MEMBER
	directoryInstitution directoryKind = C.NESTSALDO_DIRECTORY_INSTITUTION
	directoryGroup       directoryKind = C.NESTSALDO_DIRECTORY_GROUP
)

func unknownDirectoryKind() error {
	return failure("validation", "kind", "unsupported directory category")
}

type directoryPage struct {
	Entries            any                               `json:"entries"` // One of the three desktop directory DTO slices.
	InstitutionTypes   []domain.InstitutionType          `json:"institutionTypes"`
	DefaultIconsByType map[domain.InstitutionType]string `json:"defaultIconsByType"`
	Icons              []string                          `json:"icons"`
}

func listDirectory(app *application.Service, kind directoryKind, includeArchived bool) (directoryPage, error) {
	ctx := context.Background()
	service := directory.NewService(app)
	var page directoryPage
	var err error
	switch kind {
	case directoryMember:
		page.Entries, err = service.ListMembers(ctx, includeArchived)
	case directoryInstitution:
		page.Entries, err = service.ListInstitutions(ctx, includeArchived)
	case directoryGroup:
		page.Entries, err = service.ListGroups(ctx, includeArchived)
	default:
		return page, unknownDirectoryKind()
	}
	if err != nil {
		return page, err
	}
	page.InstitutionTypes = domain.AllInstitutionTypes()
	page.DefaultIconsByType = make(map[domain.InstitutionType]string, len(page.InstitutionTypes))
	for _, institutionType := range page.InstitutionTypes {
		page.DefaultIconsByType[institutionType] = domain.DefaultIconForInstitutionType(institutionType)
	}
	page.Icons = slices.Compact(domain.SupportedIconKeys())
	if kind != directoryInstitution {
		page.Icons = slices.DeleteFunc(page.Icons, func(key string) bool { return strings.HasPrefix(key, "bank-logo:") })
	}
	if kind == directoryMember {
		page.Icons = append(page.Icons, domain.SupportedMemberAvatarKeys()...)
	}
	return page, nil
}

func createDirectory(app *application.Service, kind directoryKind, name, icon, institutionType string) (any, error) {
	ctx := context.Background()
	service := directory.NewService(app)
	if kind != directoryInstitution && institutionType != "" {
		return nil, failure("validation", "institutionType", "only institutions have a type")
	}
	switch kind {
	case directoryMember:
		return service.CreateMember(ctx, name, icon)
	case directoryInstitution:
		return service.CreateNativeInstitution(ctx, name, institutionType, icon)
	case directoryGroup:
		return service.CreateGroup(ctx, name, icon)
	default:
		return nil, unknownDirectoryKind()
	}
}

func editDirectory(app *application.Service, kind directoryKind, rawID string, edit application.DirectoryEdit) (any, error) {
	switch kind {
	case directoryMember:
		return applyDirectoryEdit(rawID, edit, domain.ParseMemberID, app.EditMember, wire.FromMember)
	case directoryInstitution:
		if edit.IconKey != nil && *edit.IconKey == "" {
			edit.IconKey = nil // Preserve the existing automatic selection on a name-only edit.
		}
		return applyDirectoryEdit(rawID, edit, domain.ParseInstitutionID, app.EditInstitution, wire.FromInstitution)
	case directoryGroup:
		return applyDirectoryEdit(rawID, edit, domain.ParseGroupID, app.EditGroup, wire.FromGroup)
	default:
		return nil, unknownDirectoryKind()
	}
}

func applyDirectoryEdit[ID ~string, Entity, DTO any](rawID string, edit application.DirectoryEdit,
	parse func(string) (ID, error), update func(context.Context, ID, application.DirectoryEdit) (Entity, error),
	convert func(Entity) DTO) (any, error) {
	id, err := parse(rawID)
	if err != nil {
		return nil, err
	}
	entity, err := update(context.Background(), id, edit)
	if err != nil {
		return nil, err
	}
	return convert(entity), nil
}

type directoryAccount struct {
	ID       string `json:"id"`
	Name     string `json:"name"`
	Archived bool   `json:"archived"`
}

func listInstitutionAccounts(app *application.Service, rawID string) ([]directoryAccount, error) {
	id, err := domain.ParseInstitutionID(rawID)
	if err != nil {
		return nil, err
	}
	records, err := app.ListAccounts(context.Background(), domain.AccountFilter{InstitutionID: &id, IncludeArchived: true})
	if err != nil {
		return nil, err
	}
	rows := make([]directoryAccount, 0, len(records))
	for _, record := range records {
		rows = append(rows, directoryAccount{
			ID: record.Account.ID.String(), Name: record.Account.Name, Archived: record.Account.ArchivedAt != nil,
		})
	}
	return rows, nil
}

// Zero-length text is valid at the ABI boundary. The application validates
// required names and chooses default icons for newly created objects.
func directoryText(text C.nestsaldo_text, field string) (string, error) {
	if text.length == 0 {
		return "", nil
	}
	return readText(text, 1<<16, field)
}

//export nestsaldo_directory_list
func nestsaldo_directory_list(handle C.uint64_t, kind, includeArchived C.uint8_t, out *C.nestsaldo_buffer) C.int32_t {
	return respond(out, func() (any, error) {
		return withManagement(handle, func(s *managementSession) (any, error) {
			include, err := readFlag(includeArchived, "includeArchived")
			if err != nil {
				return nil, err
			}
			return listDirectory(s.app, directoryKind(kind), include)
		})
	})
}

//export nestsaldo_directory_accounts
func nestsaldo_directory_accounts(handle C.uint64_t, institutionID C.nestsaldo_text, out *C.nestsaldo_buffer) C.int32_t {
	return respond(out, func() (any, error) {
		return withManagement(handle, func(s *managementSession) (any, error) {
			id, err := readText(institutionID, 128, "institutionId")
			if err != nil {
				return nil, err
			}
			return listInstitutionAccounts(s.app, id)
		})
	})
}

//export nestsaldo_directory_create
func nestsaldo_directory_create(handle C.uint64_t, kind C.uint8_t, name, icon, institutionType C.nestsaldo_text, out *C.nestsaldo_buffer) C.int32_t {
	return respond(out, func() (any, error) {
		return withManagement(handle, func(s *managementSession) (any, error) {
			label, err := directoryText(name, "name")
			if err != nil {
				return nil, err
			}
			key, err := directoryText(icon, "iconKey")
			if err != nil {
				return nil, err
			}
			value, err := directoryText(institutionType, "institutionType")
			if err != nil {
				return nil, err
			}
			return createDirectory(s.app, directoryKind(kind), label, key, value)
		})
	})
}

//export nestsaldo_directory_edit
func nestsaldo_directory_edit(handle C.uint64_t, kind C.uint8_t, id, name, icon C.nestsaldo_text, out *C.nestsaldo_buffer) C.int32_t {
	return respond(out, func() (any, error) {
		return withManagement(handle, func(s *managementSession) (any, error) {
			rawID, err := readText(id, 128, "id")
			if err != nil {
				return nil, err
			}
			label, err := directoryText(name, "name")
			if err != nil {
				return nil, err
			}
			key, err := directoryText(icon, "iconKey")
			if err != nil {
				return nil, err
			}
			return editDirectory(s.app, directoryKind(kind), rawID, application.DirectoryEdit{Name: &label, IconKey: &key})
		})
	})
}

//export nestsaldo_directory_set_archived
func nestsaldo_directory_set_archived(handle C.uint64_t, kind C.uint8_t, id C.nestsaldo_text, archived C.uint8_t, out *C.nestsaldo_buffer) C.int32_t {
	return respond(out, func() (any, error) {
		return withManagement(handle, func(s *managementSession) (any, error) {
			rawID, err := readText(id, 128, "id")
			if err != nil {
				return nil, err
			}
			flag, err := readFlag(archived, "archived")
			if err != nil {
				return nil, err
			}
			return editDirectory(s.app, directoryKind(kind), rawID, application.DirectoryEdit{Archived: &flag})
		})
	})
}
