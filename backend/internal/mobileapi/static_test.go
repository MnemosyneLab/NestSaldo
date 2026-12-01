package mobileapi

import (
	"net/http"
	"net/http/httptest"
	"testing"
	"testing/fstest"
)

func staticRequest(s *Server, method, target string) *httptest.ResponseRecorder {
	r := httptest.NewRequest(method, "http://127.0.0.1:9443"+target, nil)
	r.Header.Set("Accept-Encoding", "gzip")
	w := httptest.NewRecorder()
	s.ServeHTTP(w, r)
	return w
}

func TestMobileStaticAssetAllowlist(t *testing.T) {
	assets := fstest.MapFS{
		"mobile.html": {Data: []byte("<html>synthetic mobile shell</html>")},
	}
	for _, name := range []string{"assets/logo-mark-test.png", "assets/mobile-test.js", "assets/mobile-test.css", "assets/font-test.woff2", "assets/private.json", "assets/mobile-test.js.map", "assets/page.html", "assets/image.svg", "logo.png"} {
		assets[name] = &fstest.MapFile{Data: []byte("synthetic asset")}
	}
	s := New(nil, "", assets)
	s.config = Config{Listen: "127.0.0.1:9443"}
	for _, tc := range []struct {
		method, target string
		status         int
	}{
		{"GET", "/", 200},
		{"GET", "/mobile.html", 200},
		{"GET", "/assets/logo-mark-test.png", 200},
		{"GET", "/assets/mobile-test.js", 200},
		{"GET", "/assets/mobile-test.css", 200},
		{"GET", "/assets/font-test.woff2", 200},
		{"GET", "/assets/private.json", 404},
		{"GET", "/assets/mobile-test.js.map", 404},
		{"GET", "/assets/page.html", 404},
		{"GET", "/assets/image.svg", 404},
		{"GET", "/logo.png", 404},
		{"GET", "/assets/../logo.png", 404},
		{"GET", "/assets/missing.png", 404},
		{"POST", "/assets/logo-mark-test.png", 404},
	} {
		t.Run(tc.method+tc.target, func(t *testing.T) {
			w := staticRequest(s, tc.method, tc.target)
			if w.Code != tc.status {
				t.Fatalf("status = %d, want %d", w.Code, tc.status)
			}
		})
	}
	w := staticRequest(s, "GET", "/assets/logo-mark-test.png")
	if w.Header().Get("Content-Type") != "image/png" || w.Header().Get("Cache-Control") != "public, max-age=31536000, immutable" || w.Header().Get("Content-Encoding") != "" || w.Body.String() != "synthetic asset" {
		t.Fatalf("PNG response: headers=%v body=%q", w.Header(), w.Body.String())
	}
}
