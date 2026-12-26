// Package backup owns the on-disk backup container, restore journal, and
// last-backup status sidecar. It does not open the live business database.
package backup

import (
	"archive/zip"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/infrastructure/sqlite"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/jsoncodec"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/version"
)

const (
	FormatVersion   = 2
	BackupKindFull  = "full"
	MemberManifest  = "manifest.json"
	MemberDatabase  = "database.sqlite"
	MemberSettings  = "settings.json"
	MaxMemberBytes  = 1 << 30
	MaxTotalBytes   = (1 << 30) + (1 << 20)
	MaxManifestSize = 64 << 10
	MaxSettingsSize = 1 << 20
	FileExt         = ".nestsaldo-backup"
)

type MemberMeta struct {
	SHA256    string `json:"sha256"`
	SizeBytes int64  `json:"size_bytes"`
}

type Manifest struct {
	FormatVersion int                   `json:"format_version"`
	BackupKind    string                `json:"backup_kind"`
	AppName       string                `json:"app_name"`
	AppVersion    string                `json:"app_version"`
	AppBuild      string                `json:"app_build"`
	SchemaVersion int                   `json:"schema_version"`
	CreatedAt     string                `json:"created_at"`
	Members       map[string]MemberMeta `json:"members"`
	RowCounts     sqlite.EntityCounts   `json:"row_counts"`
}

type Package struct {
	Manifest Manifest
	Database []byte
	Settings []byte
}

func NewManifest(createdAt time.Time, database, settings []byte, counts sqlite.EntityCounts) Manifest {
	return Manifest{
		FormatVersion: FormatVersion,
		BackupKind:    BackupKindFull,
		AppName:       version.Name,
		AppVersion:    strings.TrimPrefix(version.Version, "v"),
		AppBuild:      version.Build,
		SchemaVersion: sqlite.CurrentSchemaVersion,
		CreatedAt:     createdAt.UTC().Format(time.RFC3339),
		Members: map[string]MemberMeta{
			MemberDatabase: {SHA256: sha256Hex(database), SizeBytes: int64(len(database))},
			MemberSettings: {SHA256: sha256Hex(settings), SizeBytes: int64(len(settings))},
		},
		RowCounts: counts,
	}
}

func sha256Hex(data []byte) string {
	sum := sha256.Sum256(data)
	return hex.EncodeToString(sum[:])
}

func WritePackage(dest string, pkg Package) error {
	return writePackage(dest, pkg, nil)
}

func writePackage(dest string, pkg Package, replace os.FileInfo) error {
	if err := validateManifestVersion(pkg.Manifest); err != nil {
		return err
	}
	if err := validateFileExtension(dest); err != nil {
		return err
	}
	dir := filepath.Dir(dest)
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return &domain.Error{Code: domain.ErrUnavailable, Message: "backup directory could not be created"}
	}
	manifestBytes, err := jsoncodec.MarshalIndent(pkg.Manifest, "", "  ")
	if err != nil {
		return &domain.Error{Code: domain.ErrUnavailable, Message: "backup manifest could not be encoded"}
	}
	manifestBytes = append(manifestBytes, '\n')
	if int64(len(manifestBytes)) > MaxManifestSize {
		return &domain.Error{Code: domain.ErrBackupInvalidFormat, Message: "backup manifest exceeds the size limit"}
	}
	tmp, err := os.CreateTemp(dir, ".nestsaldo-backup-*.tmp")
	if err != nil {
		return &domain.Error{Code: domain.ErrUnavailable, Message: "backup temporary file could not be created"}
	}
	tmpName := tmp.Name()
	cleanup := true
	defer func() {
		if cleanup {
			_ = os.Remove(tmpName)
		}
	}()
	if err := tmp.Chmod(0o600); err != nil {
		_ = tmp.Close()
		return &domain.Error{Code: domain.ErrUnavailable, Message: "backup permissions could not be set"}
	}
	zipWriter := zip.NewWriter(tmp)
	for _, member := range []struct {
		name string
		data []byte
	}{
		{MemberManifest, manifestBytes},
		{MemberDatabase, pkg.Database},
		{MemberSettings, pkg.Settings},
	} {
		header := &zip.FileHeader{Name: member.name, Method: zip.Deflate}
		header.SetMode(0o600)
		writer, err := zipWriter.CreateHeader(header)
		if err != nil {
			_ = zipWriter.Close()
			_ = tmp.Close()
			return &domain.Error{Code: domain.ErrUnavailable, Message: "backup archive could not be written"}
		}
		if _, err := writer.Write(member.data); err != nil {
			_ = zipWriter.Close()
			_ = tmp.Close()
			return &domain.Error{Code: domain.ErrUnavailable, Message: "backup archive could not be written"}
		}
	}
	if err := zipWriter.Close(); err != nil {
		_ = tmp.Close()
		return &domain.Error{Code: domain.ErrUnavailable, Message: "backup archive could not be closed"}
	}
	if err := tmp.Sync(); err != nil {
		_ = tmp.Close()
		return &domain.Error{Code: domain.ErrUnavailable, Message: "backup archive could not be flushed"}
	}
	if err := tmp.Close(); err != nil {
		return &domain.Error{Code: domain.ErrUnavailable, Message: "backup archive could not be closed"}
	}
	if _, err := readArchive(tmpName); err != nil {
		return err
	}
	cleanup, err = publishBackup(tmpName, dest, replace)
	if err != nil {
		return err
	}
	if err := syncDir(dir); err != nil {
		return &domain.Error{Code: domain.ErrUnavailable, Message: "backup directory could not be flushed"}
	}
	return nil
}

func validateFileExtension(path string) error {
	if !strings.HasSuffix(strings.ToLower(path), FileExt) {
		return &domain.Error{Code: domain.ErrBackupInvalidFormat, Message: "backup file must use the " + FileExt + " extension"}
	}
	return nil
}

func ReadPackage(path string) (Package, error) {
	if err := validateFileExtension(path); err != nil {
		return Package{}, err
	}
	return readArchive(path)
}

func readArchive(path string) (Package, error) {
	reader, err := zip.OpenReader(path)
	if err != nil {
		return Package{}, &domain.Error{Code: domain.ErrBackupInvalidFormat, Message: "backup archive could not be read"}
	}
	defer reader.Close()
	if err := rejectUnsafeMembers(reader.File); err != nil {
		return Package{}, err
	}
	contents := map[string][]byte{}
	var total int64
	for _, file := range reader.File {
		name := filepath.ToSlash(file.Name)
		if file.FileInfo().IsDir() || strings.HasSuffix(name, "/") {
			return Package{}, &domain.Error{Code: domain.ErrBackupInvalidFormat, Message: "backup archive contains a directory"}
		}
		limit := memberSizeLimit(name)
		if file.UncompressedSize64 > uint64(limit) {
			return Package{}, memberSizeError(name)
		}
		opened, err := file.Open()
		if err != nil {
			return Package{}, &domain.Error{Code: domain.ErrBackupInvalidFormat, Message: "backup member could not be read"}
		}
		limited := io.LimitReader(opened, limit+1)
		data, err := io.ReadAll(limited)
		_ = opened.Close()
		if err != nil {
			return Package{}, &domain.Error{Code: domain.ErrBackupInvalidFormat, Message: "backup member could not be read"}
		}
		if int64(len(data)) > limit {
			return Package{}, memberSizeError(name)
		}
		total += int64(len(data))
		if total > MaxTotalBytes {
			return Package{}, &domain.Error{Code: domain.ErrBackupInvalidFormat, Message: "backup archive exceeds the size limit"}
		}
		contents[name] = data
	}
	required := []string{MemberManifest, MemberDatabase, MemberSettings}
	for _, name := range required {
		if _, ok := contents[name]; !ok {
			return Package{}, &domain.Error{Code: domain.ErrBackupMissingMember, Message: "backup archive is missing a required file"}
		}
	}
	if len(contents) != 3 {
		return Package{}, &domain.Error{Code: domain.ErrBackupInvalidFormat, Message: "backup archive contains unexpected files"}
	}
	var manifest Manifest
	if err := jsoncodec.Unmarshal(contents[MemberManifest], &manifest); err != nil {
		return Package{}, &domain.Error{Code: domain.ErrBackupInvalidFormat, Message: "backup manifest could not be parsed"}
	}
	if err := validateManifestVersion(manifest); err != nil {
		return Package{}, err
	}
	if err := verifyMember(manifest, MemberDatabase, contents[MemberDatabase]); err != nil {
		return Package{}, err
	}
	if err := verifyMember(manifest, MemberSettings, contents[MemberSettings]); err != nil {
		return Package{}, err
	}
	return Package{Manifest: manifest, Database: contents[MemberDatabase], Settings: contents[MemberSettings]}, nil
}

func validateManifestVersion(manifest Manifest) error {
	if manifest.FormatVersion != FormatVersion {
		return &domain.Error{Code: domain.ErrBackupInvalidFormat, Message: "backup format is not supported"}
	}
	if manifest.AppName != version.Name {
		return &domain.Error{Code: domain.ErrBackupInvalidFormat, Message: "backup manifest is not for " + version.Name}
	}
	if !sqlite.SupportsBackupSchema(manifest.SchemaVersion) {
		return &domain.Error{Code: domain.ErrBackupSchemaUnsupported, Message: "backup does not use the native database schema"}
	}
	return nil
}

func verifyMember(manifest Manifest, name string, data []byte) error {
	meta, ok := manifest.Members[name]
	if !ok {
		return &domain.Error{Code: domain.ErrBackupMissingMember, Message: "backup manifest is missing a member checksum"}
	}
	if meta.SizeBytes != int64(len(data)) {
		return &domain.Error{Code: domain.ErrBackupChecksumFailed, Message: "backup member size does not match the manifest"}
	}
	if !strings.EqualFold(meta.SHA256, sha256Hex(data)) {
		return &domain.Error{Code: domain.ErrBackupChecksumFailed, Message: "backup member checksum does not match the manifest"}
	}
	return nil
}

func memberSizeLimit(name string) int64 {
	switch name {
	case MemberManifest:
		return MaxManifestSize
	case MemberSettings:
		return MaxSettingsSize
	default:
		return MaxMemberBytes
	}
}

func memberSizeError(name string) error {
	switch name {
	case MemberManifest:
		return &domain.Error{Code: domain.ErrBackupInvalidFormat, Message: "backup manifest exceeds the size limit"}
	case MemberSettings:
		return &domain.Error{Code: domain.ErrBackupInvalidFormat, Message: "backup settings exceed the size limit"}
	default:
		return &domain.Error{Code: domain.ErrBackupInvalidFormat, Message: "backup member exceeds the size limit"}
	}
}

func rejectUnsafeMembers(files []*zip.File) error {
	seen := make(map[string]struct{}, len(files))
	for _, file := range files {
		name := filepath.ToSlash(file.Name)
		if name != MemberManifest && name != MemberDatabase && name != MemberSettings {
			return &domain.Error{Code: domain.ErrBackupInvalidFormat, Message: "backup archive contains an unexpected file"}
		}
		if _, exists := seen[name]; exists {
			return &domain.Error{Code: domain.ErrBackupInvalidFormat, Message: "backup archive contains duplicate files"}
		}
		seen[name] = struct{}{}
		if strings.Contains(name, "..") || strings.Contains(name, "/") || strings.Contains(name, "\\") {
			return &domain.Error{Code: domain.ErrBackupInvalidFormat, Message: "backup archive contains an unsafe path"}
		}
		if file.Mode()&os.ModeSymlink != 0 {
			return &domain.Error{Code: domain.ErrBackupInvalidFormat, Message: "backup archive contains a symbolic link"}
		}
	}
	return nil
}

func DefaultBackupFileName(now time.Time) string {
	return fmt.Sprintf("%s Backup %s%s", version.DisplayName, now.Local().Format("2006-01-02 15-04"), FileExt)
}

func ExtractDatabase(pkg Package, dest string) error {
	return restoreFiles{syncDir}.extractDatabase(pkg, dest)
}

func (fs restoreFiles) extractDatabase(pkg Package, dest string) (result error) {
	if err := validateManifestVersion(pkg.Manifest); err != nil {
		return err
	}
	if err := os.MkdirAll(filepath.Dir(dest), 0o700); err != nil {
		return &domain.Error{Code: domain.ErrUnavailable, Message: "restore directory could not be created"}
	}
	tmp, err := os.CreateTemp(filepath.Dir(dest), ".nestsaldo-restore-*.tmp")
	if err != nil {
		return &domain.Error{Code: domain.ErrUnavailable, Message: "restore staging file could not be created"}
	}
	// Only the main file is ours until we have ruled out pre-existing
	// siblings. The caller takes ownership only after the directory sync.
	owned := tmp.Name()
	defer func() {
		if result != nil {
			if err := removeStagingFiles(owned, ""); err != nil {
				result = errors.Join(result, err)
			}
		}
	}()
	if err := tmp.Chmod(0o600); err != nil {
		_ = tmp.Close()
		return &domain.Error{Code: domain.ErrUnavailable, Message: "restore staging permissions could not be set"}
	}
	if _, err := tmp.Write(pkg.Database); err != nil {
		_ = tmp.Close()
		return &domain.Error{Code: domain.ErrUnavailable, Message: "restore staging file could not be written"}
	}
	if err := tmp.Sync(); err != nil {
		_ = tmp.Close()
		return &domain.Error{Code: domain.ErrUnavailable, Message: "restore staging file could not be flushed"}
	}
	if err := tmp.Close(); err != nil {
		return &domain.Error{Code: domain.ErrUnavailable, Message: "restore staging file could not be closed"}
	}
	if err := requireUnusedGroup(owned, false); err != nil {
		return err
	}
	// Migration checkpoints and closes the private copy. Discard only
	// sidecars from this attempt before publishing the standalone file.
	prepareErr := sqlite.PrepareExtractedBackup(context.Background(), owned, pkg.Manifest.SchemaVersion)
	if err := removeStagingFiles(owned, "-wal", "-shm", "-journal"); err != nil {
		return errors.Join(prepareErr, err)
	}
	if prepareErr != nil {
		return prepareErr
	}
	if err := requireUnusedGroup(dest, true); err != nil {
		return err
	}
	if err := moveBackupNoReplace(owned, dest); err != nil {
		return &domain.Error{Code: domain.ErrUnavailable, Message: "restore staging file could not be installed"}
	}
	owned = dest
	if err := fs.syncDir(filepath.Dir(dest)); err != nil {
		return &domain.Error{Code: domain.ErrUnavailable, Message: "the restore staging directory could not be flushed"}
	}
	return nil
}

func syncDir(dir string) error {
	handle, err := os.Open(dir)
	if err != nil {
		return err
	}
	defer handle.Close()
	return handle.Sync()
}

func WriteAtomicFile(path string, data []byte, perm os.FileMode) error {
	return restoreFiles{syncDir}.writeAtomicFile(path, data, perm)
}

func (fs restoreFiles) writeAtomicFile(path string, data []byte, perm os.FileMode) error {
	if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
		return err
	}
	tmp, err := os.CreateTemp(filepath.Dir(path), ".nestsaldo-sidecar-*.tmp")
	if err != nil {
		return err
	}
	tmpName := tmp.Name()
	if err := tmp.Chmod(perm); err != nil {
		_ = tmp.Close()
		_ = os.Remove(tmpName)
		return err
	}
	if _, err := tmp.Write(data); err != nil {
		_ = tmp.Close()
		_ = os.Remove(tmpName)
		return err
	}
	if err := tmp.Sync(); err != nil {
		_ = tmp.Close()
		_ = os.Remove(tmpName)
		return err
	}
	if err := tmp.Close(); err != nil {
		_ = os.Remove(tmpName)
		return err
	}
	if err := os.Rename(tmpName, path); err != nil {
		_ = os.Remove(tmpName)
		return err
	}
	return fs.syncDir(filepath.Dir(path))
}
