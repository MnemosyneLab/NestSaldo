package main

/*
#include "NestSaldoAccounts.h"
*/
import "C"

import (
	"context"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/liquidity"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
)

//export nestsaldo_tasks_and_checks
func nestsaldo_tasks_and_checks(handle C.uint64_t, operation, payload C.nestsaldo_text, out *C.nestsaldo_buffer) C.int32_t {
	return respond(out, func() (any, error) {
		verb, err := readText(operation, 32, "operation")
		if err != nil {
			return nil, err
		}
		return withManagement(handle, func(s *managementSession) (any, error) {
			ctx := context.Background()
			service := liquidity.NewService(s.app)
			switch verb {
			case "upcoming":
				return service.UpcomingActions(ctx)
			case "review_alerts":
				return accountToolRequest(ctx, payload, service.ListReviewAlertsV2)
			case "review_coverage":
				return accountToolRequest(ctx, payload, service.ListReviewCoverageV2)
			case "review_evidence":
				return accountToolRequest(ctx, payload, service.ListReviewDailyEvidenceV2)
			case "review_history":
				return accountToolRequest(ctx, payload, service.ListReviewEpisodeHistoryV2)
			case "review_events":
				return accountToolRequest(ctx, payload, service.ListReviewEpisodeEventsV2)
			case "review_acknowledge":
				return accountToolRequest(ctx, payload, service.AcknowledgeReviewEpisodeV2)
			case "review_suppressions":
				return accountToolRequest(ctx, payload, service.ListReviewSuppressionsV2)
			case "review_ignore":
				return accountToolRequest(ctx, payload, service.SetReviewSuppressionV2)
			case "review_clear":
				return accountToolRequest(ctx, payload, func(ctx context.Context, req liquidity.ClearReviewSuppressionV2Request) (struct{}, error) {
					return struct{}{}, service.ClearReviewSuppressionV2(ctx, req)
				})
			case "review_reconcile":
				return service.ReconcileInvestmentReviewsV2(ctx)
			case "review_rules":
				return accountToolRequest(ctx, payload, service.ListReviewRulesV2)
			case "review_create":
				return accountToolRequest(ctx, payload, service.CreateReviewRuleV2)
			case "review_update":
				return accountToolRequest(ctx, payload, service.UpdateReviewRuleV2)
			case "review_archive":
				return accountToolRequest(ctx, payload, service.ArchiveReviewRuleV2)
			case "review_preview":
				return accountToolRequest(ctx, payload, service.PreviewReviewRuleV2)
			case "review_defaults":
				return domain.ReviewRuleSpec{
					SpecVersion: domain.ReviewSpecVersion, MetricPolicyVersion: domain.ReviewMetricPolicyVersion,
					Evaluator: domain.ReviewEvaluator, Target: domain.ReviewRuleTarget{Kind: "all_current"},
					Schedule:      domain.ReviewRuleSchedule{Period: "calendar_day", CutoffVersion: domain.ReviewCutoffVersion},
					TriggerPolicy: domain.ReviewTriggerPolicy{Kind: "single"}, DataPolicy: domain.DefaultReviewRuleDataPolicy(),
				}, nil
			default:
				return nil, failure("validation", "operation", "unsupported tasks operation")
			}
		})
	})
}
