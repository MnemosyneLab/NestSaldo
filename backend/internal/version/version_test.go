package version

import "testing"

func TestNativeReleaseMetadata(t *testing.T) {
	if Version != "v2.0.0-dev.1" {
		t.Fatalf("Version = %q, want v2.0.0-dev.1", Version)
	}
	if Build != "1" {
		t.Fatalf("Build = %q, want 1", Build)
	}
	if AppID != "com.mnemosynelab.nestworth" {
		t.Fatalf("AppID = %q, want com.mnemosynelab.nestworth", AppID)
	}
}
