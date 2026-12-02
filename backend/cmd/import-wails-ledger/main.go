// import-wails-ledger creates an isolated native backup from a trusted Wails ledger.
package main

import (
	"context"
	"flag"
	"fmt"
	"os"
	"os/signal"
	"syscall"

	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/jsoncodec"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/wailsimport"
)

func main() {
	os.Exit(run())
}

func run() int {
	flags := flag.NewFlagSet("import-wails-ledger", flag.ContinueOnError)
	source := flags.String("source", "", "trusted Wails schema 23 SQLite file")
	output := flags.String("output", "", "new directory for the native backup and report")
	check := flags.Bool("check", false, "validate the entire conversion privately without publishing")
	if err := flags.Parse(os.Args[1:]); err != nil {
		if err == flag.ErrHelp {
			return 0
		}
		return 2
	}
	if flags.NArg() != 0 || *source == "" || (*output != "") == *check {
		fmt.Fprintln(os.Stderr, "Usage: import-wails-ledger --source PATH (--output NEW_DIRECTORY | --check)")
		return 2
	}
	ctx, cancel := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer cancel()
	report, err := wailsimport.Run(ctx, *source, *output, *check)
	if err != nil {
		fmt.Fprintln(os.Stderr, "Import failed:", err)
		return 1
	}
	raw, err := jsoncodec.MarshalIndent(report, "", "  ")
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		return 1
	}
	fmt.Println(string(raw))
	return 0
}
