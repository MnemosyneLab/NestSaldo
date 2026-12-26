package settings

import (
	"bytes"
	"errors"
	"log/slog"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/jsoncodec"
)

// ConfigurationReader loads private ledger configuration without granting write access.
type ConfigurationReader interface {
	LoadConfiguration(key string) ([]byte, bool, error)
}

// ConfigurationRepository stores private application state in the household DB.
// A missing key is distinct from a saved empty credential (explicit revocation).
type ConfigurationRepository interface {
	ConfigurationReader
	SaveConfiguration(key string, value []byte) error
	RecentOperationSummaries(limit int) ([]MCPOperationSummary, error)
	CoreSettings() (currency, timezone string, err error)
}

// DurableSettingsKey stores private ledger preferences in app_configuration.
const DurableSettingsKey = "settings"

// MCPConnectionKey holds the active listener identity and authorization.
// New backups exclude the row. Restore also removes it from older archives' installed copies.
const MCPConnectionKey = "mcp.connection"

// MCPOperationKeyPrefix namespaces MCP operation receipts in app_configuration.
const MCPOperationKeyPrefix = "mcp.operation."

// MCPPlanKeyPrefix namespaces staged MCP preview plans in app_configuration.
const MCPPlanKeyPrefix = "mcp.plan."

// MCPOperationSummary is the metadata displayed in the native settings list.
type MCPOperationSummary struct {
	ID        string `json:"id"`
	Tool      string `json:"tool"`
	Status    string `json:"status"`
	CreatedAt string `json:"createdAt"`
}

type durableSettings struct {
	Currency        string `json:"currency"`
	Timezone        string `json:"timezone"`
	FXProvider      string `json:"fx_provider"`
	QuoteCacheTTL   string `json:"quote_cache_ttl"`
	CoinGeckoAPIKey string `json:"coingecko_api_key"`

	AutoGenerateReports bool `json:"auto_generate_reports,omitempty"`
	AutoUpdateReports   bool `json:"auto_update_reports,omitempty"`
}

func durable(value Settings) durableSettings {
	return durableSettings{
		Currency: value.Currency, Timezone: value.Timezone, FXProvider: value.FXProvider,
		QuoteCacheTTL: value.QuoteCacheTTL, CoinGeckoAPIKey: value.CoinGeckoAPIKey,
		AutoGenerateReports: value.AutoGenerateReports, AutoUpdateReports: value.AutoUpdateReports,
	}
}
func (d durableSettings) apply(value *Settings) {
	value.Currency = d.Currency
	value.Timezone = d.Timezone
	value.FXProvider = d.FXProvider
	value.QuoteCacheTTL = d.QuoteCacheTTL
	value.CoinGeckoAPIKey = d.CoinGeckoAPIKey
	value.AutoGenerateReports = d.AutoGenerateReports
	value.AutoUpdateReports = d.AutoUpdateReports
}

// OnlyReportAutomationChanged proves that both documents are canonical and
// differ only in the scheduling switches. Unknown settings fail closed.
func OnlyReportAutomationChanged(before, after []byte) bool {
	var old, next durableSettings
	if jsoncodec.Unmarshal(before, &old) != nil || jsoncodec.Unmarshal(after, &next) != nil || old == next {
		return false
	}
	canonical, err := jsoncodec.Marshal(old)
	if err != nil || !bytes.Equal(canonical, before) {
		return false
	}
	old.AutoGenerateReports, old.AutoUpdateReports = next.AutoGenerateReports, next.AutoUpdateReports
	expected, err := jsoncodec.Marshal(old)
	return err == nil && bytes.Equal(expected, after)
}

// OnlyNonFinancialSettingsChanged proves that both documents are canonical and
// differ only in non-valuation settings (report scheduling switches or provider
// credentials). Unknown or valuation-affecting settings fail closed.
func OnlyNonFinancialSettingsChanged(before, after []byte) bool {
	var old, next durableSettings
	if jsoncodec.Unmarshal(before, &old) != nil || jsoncodec.Unmarshal(after, &next) != nil || old == next {
		return false
	}
	canonical, err := jsoncodec.Marshal(old)
	if err != nil || !bytes.Equal(canonical, before) {
		return false
	}
	old.AutoGenerateReports, old.AutoUpdateReports = next.AutoGenerateReports, next.AutoUpdateReports
	old.CoinGeckoAPIKey = next.CoinGeckoAPIKey
	expected, err := jsoncodec.Marshal(old)
	return err == nil && bytes.Equal(expected, after)
}

func readDurableSettings(repository ConfigurationReader, value *Settings) (bool, error) {
	raw, found, err := repository.LoadConfiguration(DurableSettingsKey)
	if err != nil || !found {
		return found, err
	}
	var stored durableSettings
	if jsoncodec.Unmarshal(raw, &stored) != nil {
		return true, errors.New("stored application settings are invalid")
	}
	stored.apply(value)
	if value.Validate() != nil {
		return true, errors.New("stored application settings are invalid")
	}
	return true, nil
}

// ReadValuationPreferences reads the same routing and freshness policy as a
// management session. An uninitialized ledger uses the application defaults.
func ReadValuationPreferences(repository ConfigurationReader) (string, time.Duration, error) {
	value := Default()
	if _, err := readDurableSettings(repository, &value); err != nil {
		return "", 0, err
	}
	return value.FXProvider, value.QuoteCacheTTLDuration(), nil
}

// PresentationJSON is deliberately an allowlist. Adding a new secret to Settings
// cannot accidentally include it in the disposable preferences file.
func PresentationJSON(value Settings) ([]byte, error) {
	return jsoncodec.MarshalIndent(struct {
		SchemaVersion     int        `json:"schema_version"`
		LogLevel          string     `json:"log_level,omitempty"`
		Appearance        Appearance `json:"appearance"`
		Accent            Accent     `json:"accent"`
		Language          Language   `json:"language"`
		WeekStart         string     `json:"week_start"`
		DateFormat        string     `json:"date_format"`
		TimeFormat        string     `json:"time_format"`
		DecimalSeparator  string     `json:"decimal_separator"`
		GroupingSeparator string     `json:"grouping_separator"`
		DecimalPlaces     int        `json:"decimal_places"`
		WindowWidth       float32    `json:"window_width"`
		WindowHeight      float32    `json:"window_height"`
	}{value.SchemaVersion, value.LogLevel, value.Appearance, value.Accent, value.Language, value.WeekStart, value.DateFormat, value.TimeFormat, value.DecimalSeparator, value.GroupingSeparator, value.DecimalPlaces, value.WindowWidth, value.WindowHeight}, "", "  ")
}

// Attach loads durable settings from the database and initializes missing
// settings from the ledger and application defaults.
func (s *Store) Attach(repository ConfigurationRepository) error {
	s.saveMu.Lock()
	defer s.saveMu.Unlock()
	value, status, fileErr := s.loadFile()
	if fileErr != nil {
		return fileErr
	}
	found, err := readDurableSettings(repository, &value)
	if err != nil {
		return err
	}
	if !found {
		durable(Default()).apply(&value)
		currency, timezone, err := repository.CoreSettings()
		if err != nil {
			return err
		}
		if currency != "" {
			value.Currency = currency
		}
		if timezone != "" {
			value.Timezone = timezone
		}
		if err := value.Validate(); err != nil {
			return errors.New("application settings are invalid")
		}
		raw, err := jsoncodec.Marshal(durable(value))
		if err != nil {
			return err
		}
		if err := repository.SaveConfiguration(DurableSettingsKey, raw); err != nil {
			return err
		}
	}
	s.repository = repository
	if status != LoadStatusMissing && status != LoadStatusClean {
		return nil
	}
	// Rebuild missing files and strip durable fields from clean legacy files.
	// Losing optional presentation preferences must not make durable data unusable.
	if err := s.writeFile(value); err != nil {
		slog.Warn("could not rebuild presentation preferences")
	}
	return nil
}
