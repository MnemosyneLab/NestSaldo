package version

import "testing"

func TestNativeReleaseMetadata(t *testing.T) {
	if Version != "v2.0.0" {
		t.Fatalf("Version = %q, want v2.0.0", Version)
	}
	if Build != "1" {
		t.Fatalf("Build = %q, want 1", Build)
	}
	if AppID != "com.mnemosynelab.nestsaldo" {
		t.Fatalf("AppID = %q, want com.mnemosynelab.nestsaldo", AppID)
	}
}
