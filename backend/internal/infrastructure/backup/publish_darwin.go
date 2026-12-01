package backup

import "golang.org/x/sys/unix"

func moveBackupNoReplace(src, dest string) error { return unix.RenamexNp(src, dest, unix.RENAME_EXCL) }
func exchangeBackup(src, dest string) error      { return unix.RenamexNp(src, dest, unix.RENAME_SWAP) }
