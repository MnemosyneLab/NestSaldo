//go:build wailsledgerimport

package main

import (
	"context"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
)

// stageSource opens the original file group only through the OS read interface.
// SQLite reads the private copy and may create its own SHM there. Wails should
// be closed, or the source should be an extracted backup snapshot.
func stageSource(ctx context.Context, work, source string) (string, error) {
	target := filepath.Join(work, "wails.sqlite")
	type member struct {
		suffix string
		info   os.FileInfo
	}
	files := []member{{suffix: ""}, {suffix: "-wal"}}
	for i := range files {
		info, err := os.Stat(source + files[i].suffix)
		if files[i].suffix == "-wal" && errors.Is(err, os.ErrNotExist) {
			continue
		}
		if err != nil {
			return "", err
		}
		if !info.Mode().IsRegular() {
			return "", fmt.Errorf("nonregular Wails input member %q", files[i].suffix)
		}
		files[i].info = info
	}
	for _, file := range files {
		if file.info == nil {
			continue
		}
		if err := ctx.Err(); err != nil {
			return "", err
		}
		if err := copySourceMember(source+file.suffix, target+file.suffix, file.info.Size()); err != nil {
			return "", err
		}
	}
	for _, file := range files {
		current, err := os.Stat(source + file.suffix)
		if file.info == nil && errors.Is(err, os.ErrNotExist) {
			continue
		}
		if err != nil || file.info == nil || !os.SameFile(file.info, current) ||
			file.info.Size() != current.Size() || !file.info.ModTime().Equal(current.ModTime()) {
			return "", fmt.Errorf("Wails input changed while copying %q; close Wails or use an extracted backup", file.suffix)
		}
	}
	return target, nil
}

func copySourceMember(source, target string, size int64) error {
	from, err := os.Open(source)
	if err != nil {
		return err
	}
	defer from.Close()
	to, err := os.OpenFile(target, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0o600)
	if err != nil {
		return err
	}
	copied, copyErr := io.Copy(to, from)
	closeErr := to.Close()
	if err := errors.Join(copyErr, closeErr); err != nil {
		return err
	}
	if copied != size {
		return errors.New("Wails input changed size during copy")
	}
	return nil
}
