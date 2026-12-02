package main

/*
#include "NestworthAccounts.h"
*/
import "C"

import (
	"context"

	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/liquidity"
)

//export nw_tasks_and_checks
func nw_tasks_and_checks(handle C.uint64_t, operation, payload C.nw_text, out *C.nw_buffer) C.int32_t {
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
			default:
				return nil, failure("validation", "operation", "unsupported tasks operation")
			}
		})
	})
}
