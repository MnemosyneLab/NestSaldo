package application

import (
	"context"
	"errors"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
)

type PeriodAnalysisCapture struct {
	Income, Expenses CategoriesResult
	AssetChange      AssetChangeResult
	Returns          ReturnTrendResult
	ReturnDays       []ReturnDayResult
	Drivers          []AssetDriverDetailResult
}

type periodAnalysisMemo struct {
	key                         string
	stamp                       readCacheStamp
	location                    *time.Location
	today                       string
	assetsCaptured              bool
	assets, returns             domain.PeriodAnalysisResult
	assetsForced, returnsForced string
}

var errPeriodInputsChanged = errors.New("period inputs changed during capture")

// CapturePeriodAnalysis projects both report universes from one version of the
// bounded inputs. Day details use the same fold as the full return calendar.
func (s *Service) CapturePeriodAnalysis(ctx context.Context, query domain.AnalysisQuery, drivers []string) (out PeriodAnalysisCapture, err error) {
	err = s.WithWrite(ctx, func(ctx context.Context) error {
		period, err := s.capturePeriodInputs(ctx, query, true)
		if err != nil {
			return err
		}
		out.Returns, err = projectReturnTrend(period.returns, period.returnsForced, ReturnTrendPeriodReturnAmount)
		if err != nil {
			return err
		}
		out.Income = foldCategories(period.assets, period.assetsForced, CategoryIncome)
		out.Expenses = foldCategories(period.assets, period.assetsForced, CategorySpending)
		assets, waterfall := foldAssetChangeAndWaterfall(period.assets, period.assetsForced, true)
		out.AssetChange = assets
		out.ReturnDays = projectReturnDays(period.returns, period.returnsForced)
		out.Drivers = make([]AssetDriverDetailResult, 0, len(drivers))
		for _, key := range drivers {
			bucket := domain.AttributionBucket(key)
			if !isAssetBucket(bucket) {
				return &domain.Error{Code: domain.ErrValidation, Field: "driverKey", Message: "asset driver is invalid"}
			}
			out.Drivers = append(out.Drivers, foldAssetDriverWithTarget(period.assets, assets.AnalysisAvailability, bucket, waterfall[bucket]))
		}
		return nil
	})
	return out, err
}

// capturePeriodInputs serves the report and the contribution capture from the
// same versioned memo. Contribution-only misses compute just investment returns.
func (s *Service) capturePeriodInputs(ctx context.Context, query domain.AnalysisQuery, withAssets bool) (*periodAnalysisMemo, error) {
	if err := query.Validate(); err != nil {
		return nil, err
	}
	analysis := s.analysisService()
	key := analysisQueryHash(query)
	for range 3 {
		stamp, err := s.periodReadStamp(ctx)
		if err != nil {
			return nil, err
		}
		analysis.memoMu.Lock()
		cached := analysis.periodMemo
		analysis.memoMu.Unlock()
		if cached != nil && cached.key == key && cached.stamp == stamp &&
			(!withAssets || cached.assetsCaptured) && cached.today == s.clock().In(cached.location).Format(time.DateOnly) {
			return cached, nil
		}
		input, err := analysis.loadInputsWithMaintenance(ctx, query, func(ctx context.Context, from, to string) error {
			if analysis.ensureSnapshots != nil {
				if err := analysis.ensureSnapshots(ctx, from, to); err != nil {
					return err
				}
			}
			// If maintenance changed the read version, discard only the metadata
			// already read and begin again before loading the financial inputs.
			return s.checkPeriodReadStamp(ctx, stamp)
		})
		if errors.Is(err, errPeriodInputsChanged) {
			continue
		}
		if err != nil {
			return nil, err
		}
		if err := s.checkPeriodReadStamp(ctx, stamp); err != nil {
			if errors.Is(err, errPeriodInputsChanged) {
				continue
			}
			return nil, err
		}
		location, err := time.LoadLocation(input.Origin.Timezone)
		if err != nil {
			return nil, err
		}
		memo := &periodAnalysisMemo{key: key, stamp: stamp, location: location, today: s.clock().In(location).Format(time.DateOnly), assetsCaptured: withAssets}
		if withAssets {
			memo.assets, memo.assetsForced, err = computeCapturedValuation(ctx, input, query, false)
			if err != nil {
				return nil, err
			}
		}
		memo.returns, memo.returnsForced, err = computeCapturedValuation(ctx, input, query, true)
		if err != nil {
			return nil, err
		}
		if stamp.hasDBVersion {
			analysis.memoMu.Lock()
			if analysis.analysisDataGeneration == stamp.analysisGeneration {
				analysis.periodMemo = memo
			}
			analysis.memoMu.Unlock()
		}
		return memo, nil
	}
	return nil, &domain.Error{Code: domain.ErrConflict, Message: errPeriodInputsChanged.Error()}
}

func (s *Service) periodReadStamp(ctx context.Context) (readCacheStamp, error) {
	stamp, err := s.readCacheStamp(ctx)
	// The report retains its existing write permit, which advances the preview
	// revision even when coverage is already present. Cache freshness depends
	// on the persisted SQLite version and the analysis invalidation generation.
	stamp.writeRevision = 0
	return stamp, err
}

func (s *Service) checkPeriodReadStamp(ctx context.Context, want readCacheStamp) error {
	got, err := s.periodReadStamp(ctx)
	if err != nil {
		return err
	}
	if got != want {
		return errPeriodInputsChanged
	}
	return nil
}

func computeCapturedValuation(ctx context.Context, input AnalysisInputs, query domain.AnalysisQuery, investmentOnly bool) (domain.PeriodAnalysisResult, string, error) {
	result, err := computeAnalysisForValuationUniverseContext(ctx, input, query, investmentOnly)
	if query.Valuation != domain.ValuationNative || !isNativeValuationError(err) {
		return result, "", err
	}
	query.Valuation = domain.ValuationBase
	result, err = computeAnalysisForValuationUniverseContext(ctx, input, query, investmentOnly)
	return result, string(domain.ValuationBase), err
}
