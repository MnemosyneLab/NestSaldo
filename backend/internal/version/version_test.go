package version

import "testing"

func TestNativeReleaseMetadata(t *testing.T) {
	if Version != "v2.0.1" {
		t.Fatalf("Version = %q, want v2.0.1", Version)
	}
	if Build != "2" {
		t.Fatalf("Build = %q, want 2", Build)
	}
	if AppID != "com.mnemosynelab.nestsaldo" {
		t.Fatalf("AppID = %q, want com.mnemosynelab.nestsaldo", AppID)
	}
}
