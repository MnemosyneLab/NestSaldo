//go:build wailsledgerimport && !darwin && !linux

package main

import "errors"

func publishDirectory(_, _ string) error {
	return errors.New("publishing an import requires macOS or Linux")
}
