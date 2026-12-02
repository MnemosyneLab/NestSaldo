//go:build wailsledgerimport

package main

import "golang.org/x/sys/unix"

func publishDirectory(staged, output string) error {
	return unix.RenamexNp(staged, output, unix.RENAME_EXCL)
}
