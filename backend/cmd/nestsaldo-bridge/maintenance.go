package main

/*
#include "NestSaldoMaintenance.h"
*/
import "C"

import (
	"context"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/maintenance"
)

func maintenanceResponse[Response any](handle C.uint64_t, out *C.nestsaldo_buffer,
	operation func(*maintenance.Service, context.Context) (Response, error)) C.int32_t {
	return respond(out, func() (any, error) {
		return withManagement(handle, func(s *managementSession) (any, error) {
			return operation(s.maintenance, context.Background())
		})
	})
}

func maintenanceJSON[Request, Response any](handle C.uint64_t, payload C.nestsaldo_text, out *C.nestsaldo_buffer,
	operation func(*maintenance.Service, context.Context, Request) (Response, error)) C.int32_t {
	return maintenanceResponse(handle, out, func(service *maintenance.Service, ctx context.Context) (any, error) {
		var request Request
		if err := readJSONRequest(payload, &request); err != nil {
			return nil, err
		}
		return operation(service, ctx, request)
	})
}

//export nestsaldo_maintenance_health
func nestsaldo_maintenance_health(handle C.uint64_t, out *C.nestsaldo_buffer) C.int32_t {
	return maintenanceResponse(handle, out, (*maintenance.Service).Health)
}

//export nestsaldo_market_catalog
func nestsaldo_market_catalog(handle C.uint64_t, out *C.nestsaldo_buffer) C.int32_t {
	return maintenanceResponse(handle, out, (*maintenance.Service).Catalog)
}

//export nestsaldo_market_detail
func nestsaldo_market_detail(handle C.uint64_t, payload C.nestsaldo_text, out *C.nestsaldo_buffer) C.int32_t {
	return maintenanceJSON(handle, payload, out, (*maintenance.Service).Detail)
}

//export nestsaldo_market_save_manual
func nestsaldo_market_save_manual(handle C.uint64_t, payload C.nestsaldo_text, out *C.nestsaldo_buffer) C.int32_t {
	return maintenanceJSON(handle, payload, out, (*maintenance.Service).SaveManual)
}

//export nestsaldo_market_set_source
func nestsaldo_market_set_source(handle C.uint64_t, payload C.nestsaldo_text, out *C.nestsaldo_buffer) C.int32_t {
	return maintenanceJSON(handle, payload, out, (*maintenance.Service).SetSource)
}

//export nestsaldo_market_sync_review
func nestsaldo_market_sync_review(handle C.uint64_t, payload C.nestsaldo_text, out *C.nestsaldo_buffer) C.int32_t {
	return maintenanceJSON(handle, payload, out, (*maintenance.Service).ReviewSync)
}

//export nestsaldo_market_sync_confirm
func nestsaldo_market_sync_confirm(handle C.uint64_t, payload C.nestsaldo_text, out *C.nestsaldo_buffer) C.int32_t {
	return maintenanceJSON(handle, payload, out, (*maintenance.Service).ConfirmSync)
}

//export nestsaldo_market_sync_job
func nestsaldo_market_sync_job(handle C.uint64_t, payload C.nestsaldo_text, out *C.nestsaldo_buffer) C.int32_t {
	return maintenanceJSON(handle, payload, out, func(service *maintenance.Service, _ context.Context, request maintenance.SyncJobRequest) (maintenance.SyncJobDTO, error) {
		return service.SyncJob(request), nil
	})
}

//export nestsaldo_market_sync_cancel
func nestsaldo_market_sync_cancel(handle C.uint64_t, jobID C.nestsaldo_text, out *C.nestsaldo_buffer) C.int32_t {
	return maintenanceResponse(handle, out, func(service *maintenance.Service, _ context.Context) (any, error) {
		id, err := readText(jobID, 128, "jobId")
		if err != nil {
			return nil, err
		}
		return service.CancelSync(id), nil
	})
}

//export nestsaldo_snapshot_state
func nestsaldo_snapshot_state(handle C.uint64_t, out *C.nestsaldo_buffer) C.int32_t {
	return maintenanceResponse(handle, out, (*maintenance.Service).SnapshotState)
}

//export nestsaldo_snapshot_review
func nestsaldo_snapshot_review(handle C.uint64_t, payload C.nestsaldo_text, out *C.nestsaldo_buffer) C.int32_t {
	return maintenanceJSON(handle, payload, out, (*maintenance.Service).ReviewSnapshots)
}

//export nestsaldo_snapshot_confirm
func nestsaldo_snapshot_confirm(handle C.uint64_t, payload C.nestsaldo_text, out *C.nestsaldo_buffer) C.int32_t {
	return maintenanceJSON(handle, payload, out, (*maintenance.Service).ConfirmSnapshot)
}

//export nestsaldo_snapshot_discard
func nestsaldo_snapshot_discard(handle C.uint64_t, planID C.nestsaldo_text, out *C.nestsaldo_buffer) C.int32_t {
	return maintenanceResponse(handle, out, func(service *maintenance.Service, _ context.Context) (any, error) {
		id, err := readText(planID, 128, "planId")
		if err != nil {
			return nil, err
		}
		service.DiscardSnapshot(id)
		return nil, nil
	})
}
