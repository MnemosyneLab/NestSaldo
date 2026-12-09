package application

import (
	"context"
	"errors"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
)

type WealthHistoryCalendar struct {
	Timezone       string `json:"timezone"`
	OriginDate     string `json:"originDate"`
	Today          string `json:"today"`
	LastClosedDate string `json:"lastClosedDate"`
	DefaultDate    string `json:"defaultDate,omitempty"`
	DefaultFrom    string `json:"defaultFrom,omitempty"`
	DefaultTo      string `json:"defaultTo,omitempty"`
	MaxSeriesDays  int    `json:"maxSeriesDays"`
}

type WealthHistorySnapshot struct {
	Date            string  `json:"date"`
	CutoffAt        string  `json:"cutoffAt"`
	CalculatedAt    string  `json:"calculatedAt"`
	Revision        int     `json:"revision"`
	Status          string  `json:"status"`
	Currency        string  `json:"currency"`
	Complete        bool    `json:"complete"`
	ComponentCount  int     `json:"componentCount"`
	MissingCount    int     `json:"missingCount"`
	InputGeneration int     `json:"inputGeneration"`
	Assets          *string `json:"assets,omitempty"`
	Liabilities     *string `json:"liabilities,omitempty"`
	NetWorth        *string `json:"netWorth,omitempty"`
}

type WealthHistoryOverview struct {
	HistoricalOverviewResult
	LeftSnapshot  *WealthHistorySnapshot `json:"leftSnapshot,omitempty"`
	RightSnapshot *WealthHistorySnapshot `json:"rightSnapshot,omitempty"`
}

func (s *Service) WealthHistoryCalendar(ctx context.Context) (WealthHistoryCalendar, error) {
	origin, err := s.HistoryOrigin(ctx)
	if err != nil {
		return WealthHistoryCalendar{}, err
	}
	if origin == nil {
		return WealthHistoryCalendar{}, missingHistoryOrigin()
	}
	return wealthHistoryCalendar(*origin, s.clock())
}

func wealthHistoryCalendar(origin domain.HistoryOrigin, now time.Time) (WealthHistoryCalendar, error) {
	location, err := time.LoadLocation(origin.Timezone)
	if err != nil {
		return WealthHistoryCalendar{}, &domain.Error{Code: domain.ErrHistoryTimezoneRequired, Message: "invalid history timezone"}
	}
	return wealthHistoryCalendarInLocation(origin, now, location)
}

func wealthHistoryCalendarInLocation(origin domain.HistoryOrigin, now time.Time, location *time.Location) (WealthHistoryCalendar, error) {
	year, month, day := now.In(location).Date()
	today := time.Date(year, month, day, 0, 0, 0, 0, time.UTC)
	first := origin.StartedAt.In(location).Format(time.DateOnly)
	last, err := validWealthHistoryDate(today.AddDate(0, 0, -1), location, -1)
	if err != nil {
		return WealthHistoryCalendar{}, err
	}
	result := WealthHistoryCalendar{Timezone: origin.Timezone, OriginDate: first, Today: today.Format(time.DateOnly),
		LastClosedDate: last.Format(time.DateOnly), MaxSeriesDays: historicalSeriesMaxDays}
	if result.LastClosedDate < first {
		return result, nil
	}
	start, _ := time.Parse(time.DateOnly, first)
	monthEnd := time.Date(year, month, 0, 0, 0, 0, 0, time.UTC)
	defaultDate, err := validWealthHistoryDate(monthEnd, location, -1)
	if err != nil {
		return WealthHistoryCalendar{}, err
	}
	if defaultDate.Before(start) {
		defaultDate = start
	}
	from := last.AddDate(0, 0, -(historicalSeriesMaxDays - 1))
	if from.Before(start) {
		from = start
	}
	from, err = validWealthHistoryDate(from, location, 1)
	if err != nil {
		return WealthHistoryCalendar{}, err
	}
	result.DefaultDate = defaultDate.Format(time.DateOnly)
	result.DefaultFrom, result.DefaultTo = from.Format(time.DateOnly), result.LastClosedDate
	return result, nil
}

func validWealthHistoryDate(date time.Time, location *time.Location, step int) (time.Time, error) {
	for {
		_, err := historicalOverviewDayCutoff(date, location)
		if err == nil {
			return date, nil
		}
		var problem *domain.Error
		if !errors.As(err, &problem) || problem.Field != "localDate" {
			return time.Time{}, err
		}
		// A date-line change can remove a civil label from the calendar.
		date = date.AddDate(0, 0, step)
	}
}

// CurrentWealthHistory values the captured current facts, including on the
// first day of a ledger when no historical endpoint is available.
func (s *Service) CurrentWealthHistory(ctx context.Context) (HistoricalOverviewResult, error) {
	origin, err := s.HistoryOrigin(ctx)
	if err != nil {
		return HistoricalOverviewResult{}, err
	}
	if origin == nil {
		return HistoricalOverviewResult{}, missingHistoryOrigin()
	}
	now := s.clock()
	batch, err := s.repository.LoadHistoricalSnapshotBatch(ctx, origin.HouseholdID, now)
	if err != nil {
		return HistoricalOverviewResult{}, err
	}
	calendar, err := wealthHistoryCalendar(batch.Origin, now)
	if err != nil {
		return HistoricalOverviewResult{}, err
	}
	state, rows, err := s.historicalOverviewSide(ctx, &batch, calendar.Today, now, true, s.FXProviderKey(), s.QuoteCacheTTL())
	if err != nil {
		return HistoricalOverviewResult{}, err
	}
	state.AssetConcentration, err = projectWealthConcentration(rows)
	if err != nil {
		return HistoricalOverviewResult{}, err
	}
	return HistoricalOverviewResult{Timezone: calendar.Timezone, OriginDate: calendar.OriginDate, LastClosedDate: calendar.LastClosedDate,
		CapturedAt: now.UTC().Format(time.RFC3339Nano), InputGeneration: batch.InputGeneration, ResolverPolicy: domain.MarketDataResolverPolicy,
		Left: state, Rows: visibleHistoricalOverviewRows(alignHistoricalOverview(rows, nil, false), nil), Categories: []HistoricalCategoryComparison{}}, nil
}

// ReadWealthHistory reports any stored revisions independently of the replay.
// The read gate protects the capture and revision reads from ledger writers.
func (s *Service) ReadWealthHistory(ctx context.Context, date, compareTo string) (WealthHistoryOverview, error) {
	var result WealthHistoryOverview
	err := s.WithRead(ctx, func(ctx context.Context) error {
		overview, err := s.HistoricalOverview(ctx, date, compareTo)
		if err != nil {
			return err
		}
		if side := overview.Right; side != nil && side.Current {
			location, err := time.LoadLocation(overview.Timezone)
			if err != nil {
				return err
			}
			cutoff, err := time.Parse(time.RFC3339Nano, side.CutoffAt)
			if err != nil {
				return err
			}
			side.Date = cutoff.In(location).Format(time.DateOnly)
		}
		overview.Left.AssetConcentration, err = projectWealthConcentration(overview.Rows)
		if err != nil {
			return err
		}
		result.HistoricalOverviewResult = overview
		origin, err := s.HistoryOrigin(ctx)
		if err != nil {
			return err
		}
		if origin == nil {
			return missingHistoryOrigin()
		}
		state, err := s.repository.DailySnapshotState(ctx, origin.HouseholdID)
		if err != nil {
			return err
		}
		result.LeftSnapshot, err = s.wealthHistorySnapshot(ctx, origin.HouseholdID, state, overview.Left.Date)
		if err != nil || overview.Right == nil || overview.Right.Current {
			return err
		}
		if overview.Right.Date == overview.Left.Date {
			result.RightSnapshot = result.LeftSnapshot
			return nil
		}
		result.RightSnapshot, err = s.wealthHistorySnapshot(ctx, origin.HouseholdID, state, overview.Right.Date)
		return err
	})
	if err != nil {
		return WealthHistoryOverview{}, err
	}
	return result, nil
}

func (s *Service) wealthHistorySnapshot(ctx context.Context, id domain.HouseholdID, state domain.DailySnapshotState, date string) (*WealthHistorySnapshot, error) {
	day, err := time.Parse(time.DateOnly, date)
	if err != nil {
		return nil, err
	}
	snapshots, err := s.repository.ListDailyValuationSnapshots(ctx, id, day, day)
	if err != nil || len(snapshots) == 0 {
		return nil, err
	}
	snapshot := snapshots[0]
	result := WealthHistorySnapshot{Date: snapshot.LocalDate, CutoffAt: snapshot.CutoffAt.UTC().Format(time.RFC3339Nano),
		CalculatedAt: snapshot.CreatedAt.UTC().Format(time.RFC3339Nano), Revision: snapshot.Revision, Status: "ready",
		Currency: snapshot.Currency.String(), Complete: snapshot.Complete, ComponentCount: snapshot.ComponentCount,
		MissingCount: snapshot.MissingCount, InputGeneration: snapshot.InputGeneration}
	if !usableDailySnapshot(snapshot, state, date, date, true) {
		result.Status = "needs_rebuild"
	}
	if snapshot.AssetsAmount != nil {
		result.Assets = historicalString(snapshot.AssetsAmount.CanonicalAmount())
	}
	if snapshot.LiabilitiesAmount != nil {
		result.Liabilities = historicalString(snapshot.LiabilitiesAmount.CanonicalAmount())
	}
	if snapshot.NetWorthAmount != nil {
		result.NetWorth = historicalString(snapshot.NetWorthAmount.CanonicalAmount())
	}
	return &result, nil
}
