package analytics_test

import (
	"context"
	"errors"
	"testing"
	"time"

	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/analytics"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/apierror"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/apitest"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/domain"
)

func TestHoldingsReadCancellationAndLiveErrors(t *testing.T) {
	app := apitest.NewService(t)
	s := analytics.NewService(app)
	ctx, cancel := context.WithCancel(t.Context())
	cancel()
	if _, err := app.InstrumentHoldings(ctx); !errors.Is(err, context.Canceled) {
		t.Fatalf("synthetic SQLite read did not reproduce cancellation: %v", err)
	}
	id := domain.NewAccountID().String()
	tests := []struct {
		name string
		read func(context.Context) error
	}{
		{"holdings", func(ctx context.Context) error { _, err := s.InstrumentHoldings(ctx); return err }},
		{"account holdings", func(ctx context.Context) error { _, err := s.AccountHoldingDetails(ctx, id); return err }},
		{"groups", func(ctx context.Context) error { _, err := s.InstrumentHoldingGroups(ctx); return err }},
		{"account groups", func(ctx context.Context) error { _, err := s.AccountHoldingGroups(ctx, id); return err }},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			if err := tt.read(ctx); !errors.Is(err, context.Canceled) {
				t.Fatalf("read did not report cancellation: %v", err)
			}
			if err := tt.read(t.Context()); err != nil {
				t.Fatalf("replacement read failed: %v", err)
			}
			// A deadline is a real read failure, not observer abandonment.
			deadline, stop := context.WithDeadline(t.Context(), time.Unix(0, 0))
			defer stop()
			err := tt.read(deadline)
			if err == nil {
				t.Fatal("expired deadline was hidden as cancellation")
			}
			wire, ok := apierror.Parse(err.Error())
			if !ok || wire.Code != "internal" {
				t.Fatalf("deadline error contract changed: %v", err)
			}
		})
	}
	_, err := s.AccountHoldingGroups(t.Context(), "invalid-id")
	if err == nil {
		t.Fatal("live invalid read succeeded")
	}
	wire, ok := apierror.Parse(err.Error())
	if !ok || wire.Code != "validation" {
		t.Fatalf("live error contract changed: %v", err)
	}
}
