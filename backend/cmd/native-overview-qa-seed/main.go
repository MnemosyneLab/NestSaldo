// native-overview-qa-seed writes one new v2 synthetic ledger and prints the Go readback.
package main

import (
	"context"
	"flag"
	"fmt"
	"os"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/jsoncodec"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/testfixture/qaoverview"
)

func main() {
	directory := flag.String("dir", "", "absolute path to a new isolated QA directory")
	scenario := flag.String("scenario", "complete", "complete, partial, composition, asset-chart-layout, empty, accounts-empty, activity-page, activity-scroll, activity-funding, ledger-liability, reconciliation, investment-trades, maintenance-manual, maintenance-blocked, maintenance-snapshot, maintenance-scroll, wealth-boundary, asset-changes, asset-changes-balanced, asset-changes-compact, or return-trend-scroll")
	flag.Parse()
	evidence, err := qaoverview.Seed(context.Background(), *directory, *scenario, time.Now())
	if err == nil {
		encoder := jsoncodec.NewEncoder(os.Stdout)
		encoder.SetIndent("", "  ")
		err = encoder.Encode(evidence)
	}
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}
