// Package version contains the application identity shared by the UI and
// packaging workflow.
package version

const (
	Name        = "Nestworth"
	AppID       = "com.mnemosynelab.nestworth"
	Description = "A local-first personal finance desktop application for building and maintaining a personal or household balance sheet."
)

// Version and Build are variables so release packaging can stamp the exact
// version into the About window without maintaining a second code path.
var (
	Version = "v2.0.0-dev.1"
	Build   = "1"
)
