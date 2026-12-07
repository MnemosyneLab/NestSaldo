package domain

import (
	"crypto/sha256"
	"encoding/hex"
	"image"
	"image/png"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/jsoncodec"
)

func TestInstitutionLogoCatalogMatchesAtlasAndSupportedKeys(t *testing.T) {
	root := filepath.Join("..", "..", "..", "macOS", "NestSaldo", "DirectoryArtwork")
	catalogData, err := os.ReadFile(filepath.Join(root, "institution-catalog.json"))
	if err != nil {
		t.Fatal(err)
	}
	var catalog struct {
		SchemaVersion int
		TileSize      int
		Columns       int
		Icons         []struct {
			Key, Name, EnglishName, Group, Source, TileSHA256 string
			Aliases                                           []string
		}
	}
	if err := jsoncodec.Unmarshal(catalogData, &catalog); err != nil {
		t.Fatal(err)
	}
	if catalog.SchemaVersion != 1 || catalog.TileSize != 64 || catalog.Columns != 8 ||
		len(catalog.Icons) != 39 || len(institutionLogoKeys) != len(catalog.Icons) {
		t.Fatalf("unexpected institution artwork schema or count: v%d, %d pt, %d columns, %d catalog keys and %d supported keys",
			catalog.SchemaVersion, catalog.TileSize, catalog.Columns, len(catalog.Icons), len(institutionLogoKeys))
	}

	file, err := os.Open(filepath.Join(root, "institution-atlas.png"))
	if err != nil {
		t.Fatal(err)
	}
	defer file.Close()
	atlas, err := png.Decode(file)
	if err != nil {
		t.Fatal(err)
	}
	if want := image.Rect(0, 0, 512, 320); atlas.Bounds() != want {
		t.Fatalf("atlas bounds = %v, want %v", atlas.Bounds(), want)
	}

	groups := []string{"banks", "brokerages", "payments", "transit", "benefits", "crypto"}
	seenGroups := make(map[string]bool, len(groups))
	seenKeys := make(map[string]bool, len(catalog.Icons))
	tileHashes := make(map[[sha256.Size]byte]string, len(catalog.Icons))
	supported := SupportedIconKeys()
	for index, icon := range catalog.Icons {
		if _, ok := institutionLogoKeys[icon.Key]; !ok || !slices.Contains(supported, icon.Key) || seenKeys[icon.Key] {
			t.Fatalf("unknown or duplicate institution key at tile %d: %q", index, icon.Key)
		}
		seenKeys[icon.Key] = true
		slug, found := strings.CutPrefix(icon.Key, "institution-logo:")
		if !found || (icon.Source != "png/"+slug+".png" && icon.Source != "svg/"+slug+".svg") ||
			icon.Name == "" || icon.EnglishName == "" || len(icon.Aliases) == 0 || !slices.Contains(groups, icon.Group) {
			t.Fatalf("incomplete institution metadata at tile %d: %+v", index, icon)
		}
		seenGroups[icon.Group] = true
		if err := ValidateIconKey(icon.Key); err != nil {
			t.Fatal(err)
		}
		x, y := index%catalog.Columns*catalog.TileSize, index/catalog.Columns*catalog.TileSize
		hash := sha256.New()
		for dy := range catalog.TileSize {
			for dx := range catalog.TileSize {
				r, g, b, a := atlas.At(x+dx, y+dy).RGBA()
				hash.Write([]byte{byte(r >> 8), byte(g >> 8), byte(b >> 8), byte(a >> 8)})
			}
		}
		digest := [sha256.Size]byte(hash.Sum(nil))
		if got := hex.EncodeToString(digest[:]); got != icon.TileSHA256 {
			t.Fatalf("atlas tile %d for %s has digest %s, want %s", index, icon.Key, got, icon.TileSHA256)
		}
		if previous, exists := tileHashes[digest]; exists {
			t.Fatalf("same atlas tile for %s and %s", previous, icon.Key)
		}
		if digest == sha256.Sum256(make([]byte, catalog.TileSize*catalog.TileSize*4)) {
			t.Fatalf("empty atlas tile for %s", icon.Key)
		}
		tileHashes[digest] = icon.Key
	}
	if len(seenGroups) != len(groups) {
		t.Fatalf("missing institution groups: %v", seenGroups)
	}
	if err := ValidateIconKey("institution-logo:unknown"); err == nil {
		t.Fatal("unrecognized institution artwork should be rejected")
	}
}
