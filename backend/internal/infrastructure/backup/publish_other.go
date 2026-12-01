//go:build !darwin && !linux

package backup

import "os"

func moveBackupNoReplace(src, dest string) error {
	if err := os.Link(src, dest); err != nil {
		return err
	}
	return os.Remove(src)
}

// Replacing safely requires a filesystem-supported atomic exchange.
func exchangeBackup(_, _ string) error { return os.ErrInvalid }
