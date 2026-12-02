package application

import (
	"context"
	"strings"
	"time"

	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/domain"
)

// FXPairAvailability separates the quote usable now from historical evidence.
// Daily coverage comes from qualified references only, never a latest quote.
type FXPairAvailability struct {
	CurrentAvailable bool
	OpeningAnchor    string
	OpeningMissing   bool
	OpeningWork      []DateRange
	Missing          []DateRange
	PendingDate      string
	NextCheckAt      time.Time
	NeedsManual      bool
	Unavailable      bool
	fetch            []DateRange
}

func (s *Service) FXAvailability(ctx context.Context, a, b domain.CurrencyCode) (*FXPairAvailability, error) {
	hh, err := s.requireHousehold(ctx)
	if err != nil {
		return nil, err
	}
	preferences, err := s.repository.ListFXPreferences(ctx, hh.ID)
	if err != nil {
		return nil, err
	}
	pair := fxPairKey(a, b)
	for _, pref := range preferences {
		if pref.SourceKind != domain.QuoteSourceProvider || fxPairKey(pref.CurrencyA, pref.CurrencyB) != pair {
			continue
		}
		origin, err := s.HistoryOrigin(ctx)
		if err != nil {
			return nil, err
		}
		if origin == nil {
			return nil, missingHistoryOrigin()
		}
		location, err := time.LoadLocation(origin.Timezone)
		if err != nil {
			return nil, err
		}
		quotes, err := s.repository.ListFXQuotes(ctx, hh.ID)
		if err != nil {
			return nil, err
		}
		coverage, err := s.repository.ListFXHistoryCoverage(ctx, hh.ID)
		if err != nil {
			return nil, err
		}
		now := s.clock()
		plan := HistoryRepairPlan{OriginLocalDate: origin.StartedAt.In(location).Format(time.DateOnly), YesterdayLocal: now.In(location).AddDate(0, 0, -1).Format(time.DateOnly)}
		provider := s.FXProviderKey()
		item := providerFXCoverage(coverage, provider)[pair]
		status, err := evaluateFXAvailability(plan, provider, item, fxDailyDates(quotes)[pair], now, false)
		status.CurrentAvailable = selectFXQuote(pref, quotes, a, b, provider, &now) != nil
		return &status, err
	}
	return nil, nil
}

func providerFXCoverage(coverage []domain.FXHistoryCoverage, provider string) map[string]domain.FXHistoryCoverage {
	byPair := make(map[string]domain.FXHistoryCoverage, len(coverage))
	for _, item := range coverage {
		if strings.EqualFold(strings.TrimSpace(item.ProviderKey), provider) && item.SourcePolicyVersion == fxSourcePolicy(provider) {
			byPair[fxPairKey(item.BaseCurrency, item.QuoteCurrency)] = item
		}
	}
	return byPair
}

func evaluateFXAvailability(plan HistoryRepairPlan, provider string, item domain.FXHistoryCoverage, agentDates []string, now time.Time, force bool) (FXPairAvailability, error) {
	status := FXPairAvailability{Unavailable: !fxHistoryAutoRepairable(provider)}
	origin := plan.OriginLocalDate
	if origin == "" {
		return status, nil
	}
	end := plan.LastFinalizedMarketDate
	if !status.Unavailable {
		end = domain.LastEligibleFrankfurterReferenceDate(now)
	}
	daily := append(append([]string(nil), item.DailyReferenceDates...), agentDates...)
	closes := make([]domain.OracleClose, 0, len(daily))
	for _, date := range daily {
		closes = append(closes, domain.OracleClose{MarketDate: date})
	}
	anchor, missing := domain.FindOpeningAnchor(origin, closes)
	status.OpeningAnchor, status.OpeningMissing = anchor, missing
	status.Missing = dateRangesFromDates(missingFXDates(origin, end, domain.FXHistoryCoverage{
		DailyReferenceDates: daily, NoObservationDates: item.NoObservationDates,
	}))
	if status.Unavailable {
		return status, nil
	}
	start := anchor
	if missing {
		days, _, err := nextOpeningAnchorWindowForDates(daily, item.NoObservationDates, origin)
		if err != nil {
			return status, err
		}
		start, err = openingAnchorWindowStart(origin, days)
		if err != nil {
			return status, err
		}
	}
	if end < max(origin, plan.YesterdayLocal) {
		published, err := time.Parse(time.DateOnly, end)
		if err != nil {
			return status, err
		}
		candidate := published.AddDate(0, 0, 1).Format(time.DateOnly)
		if missing || candidate >= origin {
			status.PendingDate = candidate
			// The next UTC midnight is when the source day becomes eligible
			// for a request, even though its stored evidence uses day-end.
			status.NextCheckAt = published.AddDate(0, 0, 2)
		}
	}
	var fetch, anchorFetch []string
	if start <= end {
		dates, err := domain.InclusiveMarketDates(start, end)
		if err != nil {
			return status, err
		}
		closeSet, noObsSet := indexStrings(daily), indexStrings(item.NoObservationDates)
		if force {
			closeSet = indexStrings(item.DailyReferenceDates)
		}
		for _, date := range dates {
			label := string(date)
			expiry := item.NoObservationExpiresAt[label]
			decision := domain.DecideHistoryFetch(domain.HistoryFetchInput{
				Date: label, LastFinalized: end, Now: now, ForceRecheck: force,
				HasClose: hasString(closeSet, label), CloseFetchedAt: item.DailyReferenceFetchedAt[label],
				HasNoObservation: hasString(noObsSet, label), NoObservationExpiresAt: expiry,
				NoObservationHasExpiry: !expiry.IsZero(), NoObservationCheckedAt: item.NoObservationCheckedAt[label],
			})
			if decision.Action == domain.HistoryFetch {
				fetch = append(fetch, label)
				if label < origin && missing {
					anchorFetch = append(anchorFetch, label)
				}
			}
		}
	}
	status.fetch = dateRangesFromDates(fetch)
	status.OpeningWork = dateRangesFromDates(anchorFetch)
	status.NeedsManual = missing && len(anchorFetch) == 0 && (status.PendingDate == "" || status.PendingDate >= origin)
	return status, nil
}
