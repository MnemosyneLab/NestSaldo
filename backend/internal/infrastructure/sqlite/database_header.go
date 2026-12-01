package sqlite

import (
	"encoding/binary"
	"errors"
	"io"
	"os"
)

// readDatabaseHeader reads SQLite's application_id and user_version before the
// driver is allowed to touch the database. Both fields are set at initialization
// before WAL is enabled and stay fixed for a native schema.
func readDatabaseHeader(path string) (application, version int, err error) {
	file, err := os.Open(path)
	if err != nil {
		return 0, 0, err
	}
	defer file.Close()

	var header [100]byte
	if _, err := io.ReadFull(file, header[:]); errors.Is(err, io.EOF) {
		return 0, 0, nil
	} else if err != nil {
		return 0, 0, err
	}
	if string(header[:16]) != "SQLite format 3\x00" {
		return 0, 0, errors.New("invalid SQLite file header")
	}
	return int(binary.BigEndian.Uint32(header[68:72])), int(binary.BigEndian.Uint32(header[60:64])), nil
}
