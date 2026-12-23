package main

/*
#include "NestSaldoBridge.h"
*/
import "C"

import (
	"context"
	"errors"

	api "github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/settings"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/jsoncodec"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/settings"
)

type preferencesSnapshot struct {
	Preferences     api.SettingsDTO `json:"preferences"`
	BaseCurrency    string          `json:"baseCurrency,omitempty"`
	HistoryTimezone string          `json:"historyTimezone,omitempty"`
	FXProviders     []string        `json:"fxProviders"`
	KeyConfigured   bool            `json:"keyConfigured"`
}

func snapshot(m *managementSession, service *api.Service) (preferencesSnapshot, error) {
	var snapshot preferencesSnapshot
	stored, err := service.Load()
	if err != nil {
		return snapshot, err
	}
	if stored.LogLevel == "" {
		stored.LogLevel = "off"
	}
	snapshot.Preferences = stored
	snapshot.FXProviders = service.FXProviders()
	key, err := service.CoinGeckoKeyStatus()
	if err != nil {
		return snapshot, err
	}
	snapshot.KeyConfigured = key.Configured
	if m.app == nil {
		return snapshot, nil
	}
	ctx := context.Background()
	household, err := m.app.Household(ctx)
	if err != nil {
		var de *domain.Error
		if errors.As(err, &de) && de.Code == domain.ErrConflict && de.Field == "" {
			return snapshot, nil
		}
		return snapshot, err
	}
	snapshot.BaseCurrency = household.BaseCurrency.String()
	origin, err := m.app.HistoryOrigin(ctx)
	if err != nil {
		var de *domain.Error
		if !errors.As(err, &de) || de.Code != domain.ErrMissingHistoryOrigin {
			return snapshot, err
		}
	}
	if origin != nil {
		snapshot.HistoryTimezone = origin.Timezone
	}
	return snapshot, nil
}

func withPreferences(handle C.uint64_t, locale C.nestsaldo_text, out *C.nestsaldo_buffer, edit func(*api.Service, *managementSession) error) C.int32_t {
	return respond(out, func() (any, error) {
		return withManagementSession(handle, func(m *managementSession) (any, error) {
			tag, err := readText(locale, 128, "systemLocale")
			if err != nil {
				return nil, err
			}
			ready := m.app != nil
			if !ready {
				if _, err := readStartupPreferences(m.store, true); err != nil {
					return nil, err
				}
			}
			system := settings.ResolveLanguage(settings.LanguageSystem, tag)
			service := api.NewServiceWithLanguage(m.store, m.app, system, nil)
			if edit != nil {
				if err := edit(service, m); err != nil {
					return nil, err
				}
			}
			result, err := snapshot(m, service)
			if err == nil && ready {
				m.app.SetUILanguage(string(settings.ResolveLanguage(result.Preferences.Language, tag)))
			}
			return result, err
		})
	})
}

//export nestsaldo_preferences
func nestsaldo_preferences(handle C.uint64_t, locale C.nestsaldo_text, out *C.nestsaldo_buffer) C.int32_t {
	return withPreferences(handle, locale, out, nil)
}

//export nestsaldo_preferences_save
func nestsaldo_preferences_save(handle C.uint64_t, locale, delta C.nestsaldo_text, out *C.nestsaldo_buffer) C.int32_t {
	return withPreferences(handle, locale, out, func(service *api.Service, m *managementSession) error {
		raw, err := readText(delta, 8192, "preferences")
		if err != nil {
			return err
		}
		var changes map[string]string
		if err := jsoncodec.Unmarshal([]byte(raw), &changes); err != nil || changes == nil {
			return failure("validation", "preferences", "expected preference changes")
		}
		if m.app == nil {
			if _, ok := changes["language"]; !ok || len(changes) != 1 {
				return failure("onboarding_required", "", "complete ledger setup first")
			}
		}
		p, err := service.Load()
		if err != nil {
			return err
		}
		for field, value := range changes {
			switch field {
			case "appearance":
				p.Appearance = settings.Appearance(value)
			case "accent":
				p.Accent = settings.Accent(value)
			case "language":
				p.Language = settings.Language(value)
			case "autoGenerateReports", "autoUpdateReports":
				if value != "true" && value != "false" {
					return failure("validation", field, "expected true or false")
				}
				if field == "autoGenerateReports" {
					p.AutoGenerateReports = value == "true"
				} else {
					p.AutoUpdateReports = value == "true"
				}
			case "dateFormat":
				p.DateFormat = value
			case "timeFormat":
				p.TimeFormat = value
			case "decimalSeparator":
				p.DecimalSeparator = value
			case "groupingSeparator":
				p.GroupingSeparator = value
			case "fxProvider":
				p.FXProvider = value
			case "quoteCacheTTL":
				p.QuoteCacheTTL = value
			case "logLevel":
				p.LogLevel = value
			default:
				return failure("validation", "preferences", "unknown preference")
			}
		}
		if changes["autoGenerateReports"] != "" || changes["autoUpdateReports"] != "" {
			m.stopReports()
			defer m.reloadReports()
		}
		return service.Save(p)
	})
}

//export nestsaldo_preferences_reset
func nestsaldo_preferences_reset(handle C.uint64_t, locale C.nestsaldo_text, out *C.nestsaldo_buffer) C.int32_t {
	return withPreferences(handle, locale, out, func(service *api.Service, m *managementSession) error {
		if m.app == nil {
			return failure("onboarding_required", "", "complete ledger setup first")
		}
		m.stopReports()
		defer m.reloadReports()
		_, err := service.Reset()
		return err
	})
}

//export nestsaldo_preferences_set_key
func nestsaldo_preferences_set_key(handle C.uint64_t, key C.nestsaldo_text, out *C.nestsaldo_buffer) C.int32_t {
	return respond(out, func() (any, error) {
		return withManagement(handle, func(m *managementSession) (any, error) {
			value, err := readText(key, 8192, "coingecko_api_key")
			if err != nil {
				return nil, err
			}
			return api.NewService(m.store, m.app).SaveCoinGeckoAPIKey(value)
		})
	})
}

//export nestsaldo_preferences_remove_key
func nestsaldo_preferences_remove_key(handle C.uint64_t, out *C.nestsaldo_buffer) C.int32_t {
	return respond(out, func() (any, error) {
		return withManagement(handle, func(m *managementSession) (any, error) {
			return api.NewService(m.store, m.app).DeleteCoinGeckoAPIKey()
		})
	})
}
