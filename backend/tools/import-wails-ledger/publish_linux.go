//go:build wailsledgerimport

package main

import "golang.org/x/sys/unix"

func publishDirectory(staged, output string) error {
	return unix.Renameat2(unix.AT_FDCWD, staged, unix.AT_FDCWD, output, unix.RENAME_NOREPLACE)
}
