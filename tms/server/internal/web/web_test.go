package web_test

import (
	"context"
	"crypto/ed25519"
	"encoding/base64"
	"encoding/json"
	"io"
	"net/http"
	"net/http/cookiejar"
	"net/http/httptest"
	"net/url"
	"regexp"
	"strconv"
	"strings"
	"testing"

	"github.com/daypick/tms/internal/service"
	"github.com/daypick/tms/internal/store/storetest"
	"github.com/daypick/tms/internal/tms"
	"github.com/daypick/tms/internal/web"
)

var csrfRE = regexp.MustCompile(`name="csrf" value="([^"]+)"`)

func TestLoginAndSaveFlow(t *testing.T) {
	pool := storetest.Fresh(t, "tms_web_test")
	ctx := context.Background()
	svc := service.New(pool)
	if _, err := svc.EnsureAdmin(ctx, "admin@example.com", "admin-pass"); err != nil {
		t.Fatal(err)
	}
	p, err := svc.EnsureProject(ctx, "daypick", "Daypick", "en", "English")
	if err != nil {
		t.Fatal(err)
	}
	if err := svc.SetLocaleCLI(ctx, p, "vi", "Tiếng Việt", true); err != nil {
		t.Fatal(err)
	}
	if _, err := svc.ImportSource(ctx, nil, p, []tms.ArbEntry{{Key: "save", Text: "Save", Constraints: tms.Constraints{MinLength: ptrInt(2), MaxLength: ptrInt(10)}}}, false); err != nil {
		t.Fatal(err)
	}
	rows, _ := svc.Rows(ctx, p, "vi")
	keyURL := "/p/daypick/keys/" + strconv.FormatInt(rows[0].Key.ID, 10)

	pub, key, err := ed25519.GenerateKey(nil)
	if err != nil {
		t.Fatal(err)
	}
	h, err := web.New(svc, web.Options{SigningKey: key, BuildToken: "test-build"})
	if err != nil {
		t.Fatal(err)
	}
	srv := httptest.NewServer(h)
	defer srv.Close()
	jar, _ := cookiejar.New(nil)
	c := &http.Client{Jar: jar}

	body := func(resp *http.Response) string {
		defer resp.Body.Close()
		b, _ := io.ReadAll(resp.Body)
		return string(b)
	}

	// signed out: redirected to the login page
	resp, err := c.Get(srv.URL + "/p/daypick/strings")
	if err != nil {
		t.Fatal(err)
	}
	if page := body(resp); resp.Request.URL.Path != "/login" || !strings.Contains(page, "Đăng nhập") {
		t.Fatalf("not sent to login: %s", resp.Request.URL)
	}
	if csp := resp.Header.Get("Content-Security-Policy"); !strings.Contains(csp, "script-src 'self'") {
		t.Errorf("CSP: %q", csp)
	}

	// wrong password
	resp, _ = c.PostForm(srv.URL+"/login", url.Values{"email": {"admin@example.com"}, "password": {"nope"}})
	if page := body(resp); !strings.Contains(page, "Email hoặc mật khẩu không đúng") {
		t.Fatalf("wrong password page: %s", page)
	}

	resp, _ = c.PostForm(srv.URL+"/login", url.Values{"email": {"admin@example.com"}, "password": {"admin-pass"}, "next": {keyURL + "?locale=vi"}})
	page := body(resp)
	if resp.StatusCode != 200 || !strings.Contains(page, "Bản dịch") {
		t.Fatalf("editor after login: %d %s", resp.StatusCode, page)
	}
	m := csrfRE.FindStringSubmatch(page)
	if m == nil {
		t.Fatal("no CSRF token")
	}
	csrf := m[1]

	// no CSRF token: refused
	resp, _ = c.PostForm(srv.URL+keyURL+"/translate", url.Values{"locale": {"vi"}, "text": {"Lưu"}})
	if body(resp); resp.StatusCode != http.StatusForbidden {
		t.Fatalf("without CSRF: %d", resp.StatusCode)
	}

	// too long: shown again with the violation and the typed text
	resp, _ = c.PostForm(srv.URL+keyURL+"/translate", url.Values{"csrf": {csrf}, "locale": {"vi"}, "text": {"Lưu tất cả thay đổi"}})
	page = body(resp)
	if resp.StatusCode != http.StatusUnprocessableEntity || !strings.Contains(page, "Tối đa 10 ký tự") || !strings.Contains(page, "Lưu tất cả thay đổi") {
		t.Fatalf("violation page: %d", resp.StatusCode)
	}

	resp, _ = c.PostForm(srv.URL+keyURL+"/translate", url.Values{"csrf": {csrf}, "locale": {"vi"}, "text": {"Lưu"}, "go": {"stay"}})
	page = body(resp)
	if resp.StatusCode != 200 || !strings.Contains(page, "Đã lưu phiên bản v1 (đã duyệt)") {
		t.Fatalf("save: %d %s", resp.StatusCode, page)
	}

	// nothing is public before the release
	if resp, _ = http.Get(srv.URL + "/api/v1/projects/daypick/latest"); resp.StatusCode != http.StatusNotFound {
		t.Fatalf("manifest before a release: %d", resp.StatusCode)
	}

	// let the app download Vietnamese, publish and download
	resp, _ = c.PostForm(srv.URL+"/p/daypick/locales", url.Values{"csrf": {csrf}, "code": {"vi"}, "name": {"Tiếng Việt"}, "enabled": {"on"}, "downloadable": {"on"}})
	body(resp)
	resp, _ = c.PostForm(srv.URL+"/p/daypick/releases", url.Values{"csrf": {csrf}, "notes": {"lần đầu"}})
	if page = body(resp); !strings.Contains(page, "Bản #1") || !strings.Contains(page, "app_vi.arb") {
		t.Fatalf("release page: %s", page)
	}
	resp, _ = c.Get(srv.URL + "/p/daypick/releases/1/files/app_vi.arb")
	if arb := body(resp); !strings.Contains(arb, `"save": "Lưu"`) {
		t.Fatalf("arb: %s", arb)
	}

	// packaging records the app version; it needs the token
	build := func(token string) int {
		req, _ := http.NewRequest("POST", srv.URL+"/api/v1/projects/daypick/builds", strings.NewReader(`{"appVersion":"1.0.0","release":1}`))
		req.Header.Set("Authorization", "Bearer "+token)
		resp, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		body(resp)
		return resp.StatusCode
	}
	if got := build("wrong"); got != http.StatusUnauthorized {
		t.Fatalf("build with a wrong token: %d", got)
	}
	if got := build("test-build"); got != http.StatusNoContent {
		t.Fatalf("build: %d", got)
	}
	resp, _ = c.Get(srv.URL + keyURL + "?locale=vi")
	if page = body(resp); !strings.Contains(page, `<span class="tag release">#1 · app 1.0.0</span>`) {
		t.Fatal("version not marked with its release")
	}

	// the app reads the signed manifest and the bundle without signing in
	resp, _ = http.Get(srv.URL + "/api/v1/projects/daypick/latest")
	var signed struct{ Payload, Signature string }
	if err := json.Unmarshal([]byte(body(resp)), &signed); err != nil {
		t.Fatal(err)
	}
	if sig, _ := base64.StdEncoding.DecodeString(signed.Signature); !ed25519.Verify(pub, []byte(signed.Payload), sig) {
		t.Fatal("bad signature")
	}
	if !strings.Contains(signed.Payload, `"release":1`) || !strings.Contains(signed.Payload, "Tiếng Việt") {
		t.Fatalf("manifest: %s", signed.Payload)
	}
	req, _ := http.NewRequest("GET", srv.URL+"/api/v1/projects/daypick/latest", nil)
	req.Header.Set("If-None-Match", resp.Header.Get("ETag"))
	if resp, _ = http.DefaultClient.Do(req); resp.StatusCode != http.StatusNotModified {
		t.Fatalf("unchanged manifest: %d", resp.StatusCode)
	}
	resp, _ = http.Get(srv.URL + "/api/v1/projects/daypick/releases/1/vi.json")
	if b := body(resp); !strings.Contains(b, `"save":"Lưu"`) {
		t.Fatalf("bundle: %s", b)
	}
	resp, _ = http.Get(srv.URL + "/api/v1/projects/daypick/releases/2/vi.json")
	if body(resp); resp.StatusCode != http.StatusNotFound {
		t.Fatalf("missing release: %d", resp.StatusCode)
	}

	// every page renders
	for _, path := range []string{"/p/daypick", "/p/daypick/strings?filter=todo", "/p/daypick/strings?filter=pending", "/p/daypick/releases", "/p/daypick/import",
		"/p/daypick/settings", "/p/daypick/activity", "/users", "/users/1", "/account", "/static/app.css", "/static/app.js"} {
		resp, err := c.Get(srv.URL + path)
		if err != nil {
			t.Fatal(err)
		}
		if b := body(resp); resp.StatusCode != 200 {
			t.Errorf("%s: %d %s", path, resp.StatusCode, b)
		}
	}
}

func ptrInt(v int) *int { return &v }
