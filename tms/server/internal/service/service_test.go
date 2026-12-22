package service_test

import (
	"archive/zip"
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"reflect"
	"strings"
	"testing"

	"github.com/daypick/tms/internal/service"
	"github.com/daypick/tms/internal/store/storetest"
	"github.com/daypick/tms/internal/tms"
)

type fixture struct {
	ctx        context.Context
	svc        *service.Service
	p          tms.Project
	admin      tms.User
	translator tms.User
}

func ptr[T any](v T) *T { return &v }

func setup(t *testing.T) fixture {
	t.Helper()
	pool := storetest.Fresh(t, "tms_service_test")
	ctx := context.Background()
	svc := service.New(pool)
	f := fixture{ctx: ctx, svc: svc}
	if _, err := svc.EnsureAdmin(ctx, "admin@example.com", "admin-pass"); err != nil {
		t.Fatal(err)
	}
	var err error
	_, f.admin, _, err = svc.Login(ctx, "admin@example.com", "admin-pass")
	if err != nil {
		t.Fatal(err)
	}
	if f.p, err = svc.EnsureProject(ctx, "demo", "Demo", "en", "English"); err != nil {
		t.Fatal(err)
	}
	for _, l := range []string{"vi", "zh_Hans", "zh_Hant"} {
		if err := svc.SetLocale(ctx, f.admin, f.p, l, l, true); err != nil {
			t.Fatal(err)
		}
	}
	if _, err := svc.CreateUser(ctx, f.admin, "dich@example.com", "Dịch", "dich-pass", tms.RoleTranslator, []string{"vi"}); err != nil {
		t.Fatal(err)
	}
	if _, f.translator, _, err = svc.Login(ctx, "dich@example.com", "dich-pass"); err != nil {
		t.Fatal(err)
	}
	src := []tms.ArbEntry{
		{Key: "save", Text: "Save", Constraints: tms.Constraints{MinLength: ptr(2), MaxLength: ptr(12)}},
		{Key: "hello", Text: "Hello {name}"},
	}
	if _, err := svc.ImportSource(ctx, nil, f.p, src, false); err != nil {
		t.Fatal(err)
	}
	return f
}

func (f fixture) keyID(t *testing.T, key string) int64 {
	t.Helper()
	rows, err := f.svc.Rows(f.ctx, f.p, "vi")
	if err != nil {
		t.Fatal(err)
	}
	for _, r := range rows {
		if r.Key.Key == key {
			return r.Key.ID
		}
	}
	t.Fatalf("no key %s", key)
	return 0
}

func TestVersionsIncrementAndOutdated(t *testing.T) {
	f := setup(t)
	id := f.keyID(t, "save")

	v1, created, err := f.svc.SaveTranslation(f.ctx, f.translator, f.p, id, "vi", "Lưu")
	if err != nil || !created || v1.Version != 1 || v1.Status != tms.StatusPending || v1.SourceVersion != 1 {
		t.Fatalf("v1: %+v %v %v", v1, created, err)
	}
	if _, created, err := f.svc.SaveTranslation(f.ctx, f.translator, f.p, id, "vi", "Lưu"); err != nil || created {
		t.Fatalf("same text created a version: %v %v", created, err)
	}
	v2, _, err := f.svc.SaveTranslation(f.ctx, f.translator, f.p, id, "vi", "Lưu lại")
	if err != nil || v2.Version != 2 {
		t.Fatalf("v2: %+v %v", v2, err)
	}
	v3, _, err := f.svc.SaveTranslation(f.ctx, f.admin, f.p, id, "vi", "Lưu\r\nlại")
	if err != nil || v3.Version != 3 || v3.Status != tms.StatusApproved || v3.Text != "Lưu\nlại" {
		t.Fatalf("operator v3: %+v %v", v3, err)
	}
	// other locales have their own numbering
	z1, _, err := f.svc.SaveTranslation(f.ctx, f.admin, f.p, id, "zh_Hans", "保存")
	if err != nil || z1.Version != 1 {
		t.Fatalf("zh v1: %+v %v", z1, err)
	}

	if err := f.svc.UpdateSource(f.ctx, f.admin, f.p, id, "Save changes", ""); err != nil {
		t.Fatal(err)
	}
	d, err := f.svc.Detail(f.ctx, f.p, id, "vi")
	if err != nil {
		t.Fatal(err)
	}
	if d.Key.SourceVersion != 2 || len(d.Sources) != 2 || d.State != service.StateOutdated || len(d.History) != 3 {
		t.Fatalf("after source change: v%d sources=%d state=%s history=%d", d.Key.SourceVersion, len(d.Sources), d.State, len(d.History))
	}
	if got := service.Filter([]service.Row{{State: d.State}}, "outdated", ""); len(got) != 1 {
		t.Error("outdated filter")
	}
	if d.Others["zh_Hans"] != "保存" {
		t.Errorf("others: %v", d.Others)
	}
}

func TestConstraintRejection(t *testing.T) {
	f := setup(t)
	id := f.keyID(t, "save")
	_, _, err := f.svc.SaveTranslation(f.ctx, f.translator, f.p, id, "vi", "L")
	var ve *service.ValidationError
	if !errors.As(err, &ve) || ve.Violations[0].Rule != "minLength" {
		t.Fatalf("short text: %v", err)
	}
	if _, _, err := f.svc.SaveTranslation(f.ctx, f.translator, f.p, id, "vi", "Lưu toàn bộ thay đổi"); !errors.As(err, &ve) {
		t.Fatalf("long text: %v", err)
	}
	hello := f.keyID(t, "hello")
	if _, _, err := f.svc.SaveTranslation(f.ctx, f.translator, f.p, hello, "vi", "Xin chào"); !errors.As(err, &ve) || ve.Violations[0].Rule != "placeholders" {
		t.Fatalf("missing placeholder: %v", err)
	}
	// a per-locale constraint overrides the shared one
	if err := f.svc.SetConstraints(f.ctx, f.admin, f.p, id, "vi", tms.Constraints{MaxLength: ptr(25)}); err != nil {
		t.Fatal(err)
	}
	if _, _, err := f.svc.SaveTranslation(f.ctx, f.translator, f.p, id, "vi", "Lưu toàn bộ thay đổi"); err != nil {
		t.Fatalf("after override: %v", err)
	}
	// translators may not edit other languages or constraints
	if _, _, err := f.svc.SaveTranslation(f.ctx, f.translator, f.p, id, "zh_Hans", "保存"); !errors.Is(err, service.ErrForbidden) {
		t.Fatalf("other locale: %v", err)
	}
	if err := f.svc.SetConstraints(f.ctx, f.translator, f.p, id, "", tms.Constraints{}); !errors.Is(err, service.ErrForbidden) {
		t.Fatalf("translator constraints: %v", err)
	}
}

func TestReview(t *testing.T) {
	f := setup(t)
	id := f.keyID(t, "save")
	v, _, err := f.svc.SaveTranslation(f.ctx, f.translator, f.p, id, "vi", "Lưu")
	if err != nil {
		t.Fatal(err)
	}
	if err := f.svc.Review(f.ctx, f.translator, f.p, v.ID, true, ""); !errors.Is(err, service.ErrForbidden) {
		t.Fatalf("translator review: %v", err)
	}
	if err := f.svc.Review(f.ctx, f.admin, f.p, v.ID, false, ""); err == nil {
		t.Fatal("reject without note")
	}
	if err := f.svc.Review(f.ctx, f.admin, f.p, v.ID, false, "Dùng 'Lưu lại'"); err != nil {
		t.Fatal(err)
	}
	if err := f.svc.Review(f.ctx, f.admin, f.p, v.ID, true, ""); err == nil {
		t.Fatal("reviewed twice")
	}
	v2, _, err := f.svc.SaveTranslation(f.ctx, f.translator, f.p, id, "vi", "Lưu lại")
	if err != nil {
		t.Fatal(err)
	}
	// tighten the constraint: approval re-checks it
	if err := f.svc.SetConstraints(f.ctx, f.admin, f.p, id, "", tms.Constraints{MaxLength: ptr(3)}); err != nil {
		t.Fatal(err)
	}
	var ve *service.ValidationError
	if err := f.svc.Review(f.ctx, f.admin, f.p, v2.ID, true, ""); !errors.As(err, &ve) {
		t.Fatalf("approve violating text: %v", err)
	}
	if err := f.svc.SetConstraints(f.ctx, f.admin, f.p, id, "", tms.Constraints{}); err != nil {
		t.Fatal(err)
	}
	if err := f.svc.Review(f.ctx, f.admin, f.p, v2.ID, true, "ok"); err != nil {
		t.Fatal(err)
	}
	d, _ := f.svc.Detail(f.ctx, f.p, id, "vi")
	if d.State != service.StateApproved || d.History[0].ReviewedBy == "" || d.History[1].Status != tms.StatusRejected {
		t.Fatalf("after review: %s %+v", d.State, d.History)
	}
}

func TestPublishMarksReleases(t *testing.T) {
	f := setup(t)
	save, hello := f.keyID(t, "save"), f.keyID(t, "hello")
	v1, _, err := f.svc.SaveTranslation(f.ctx, f.admin, f.p, save, "vi", "Lưu")
	if err != nil {
		t.Fatal(err)
	}
	if _, _, err := f.svc.SaveTranslation(f.ctx, f.admin, f.p, save, "zh_Hans", "保存"); err != nil {
		t.Fatal(err)
	}
	if _, _, err := f.svc.SaveTranslation(f.ctx, f.translator, f.p, hello, "vi", "Xin chào {name}"); err != nil { // pending: not shipped
		t.Fatal(err)
	}
	plan, err := f.svc.Preview(f.ctx, f.p)
	if err != nil || plan.Blocked() || plan.Keys != 2 {
		t.Fatalf("plan: %+v %v", plan, err)
	}
	if _, err := f.svc.Publish(f.ctx, &f.translator, f.p, ""); !errors.Is(err, service.ErrForbidden) {
		t.Fatalf("translator publish: %v", err)
	}
	rel, err := f.svc.Publish(f.ctx, &f.admin, f.p, "first")
	if err != nil || rel.Number != 1 {
		t.Fatalf("publish: %+v %v", rel, err)
	}
	if _, err := f.svc.Publish(f.ctx, &f.admin, f.p, ""); err == nil {
		t.Fatal("published nothing new")
	}
	if err := f.svc.RecordAppBuild(f.ctx, f.p, "1.0.0", 1); err != nil {
		t.Fatal(err)
	}

	// a later version is not part of #1
	v2, _, err := f.svc.SaveTranslation(f.ctx, f.admin, f.p, save, "vi", "Lưu lại")
	if err != nil {
		t.Fatal(err)
	}
	if rel2, err := f.svc.Publish(f.ctx, &f.admin, f.p, ""); err != nil || rel2.Number != 2 {
		t.Fatalf("second publish: %+v %v", rel2, err)
	}
	d, err := f.svc.Detail(f.ctx, f.p, save, "vi")
	if err != nil {
		t.Fatal(err)
	}
	byVersion := map[int][]string{}
	for _, v := range d.History {
		byVersion[v.Version] = v.Releases
	}
	if !reflect.DeepEqual(byVersion[v1.Version], []string{"#1 · app 1.0.0"}) || !reflect.DeepEqual(byVersion[v2.Version], []string{"#2"}) {
		t.Fatalf("translation releases: %v", byVersion)
	}
	if !reflect.DeepEqual(d.Sources[0].Releases, []string{"#1 · app 1.0.0", "#2"}) {
		t.Fatalf("source releases: %v", d.Sources[0].Releases)
	}

	rel, _ = f.svc.Release(f.ctx, f.p, 1)
	files, err := f.svc.ExportFiles(f.ctx, f.p, rel)
	if err != nil {
		t.Fatal(err)
	}
	names := map[string]string{}
	for _, fl := range files {
		names[fl.Name] = string(fl.Data)
	}
	for _, n := range []string{"app_en.arb", "app_vi.arb", "app_zh_Hans.arb", "app_zh_Hant.arb", "app_zh.arb"} {
		if _, ok := names[n]; !ok {
			t.Errorf("missing %s in %v", n, files)
		}
	}
	if !strings.Contains(names["app_vi.arb"], `"save": "Lưu"`) || strings.Contains(names["app_vi.arb"], "hello") {
		t.Errorf("app_vi.arb:\n%s", names["app_vi.arb"])
	}
	if !strings.Contains(names["app_zh.arb"], `"@@locale": "zh"`) || !strings.Contains(names["app_zh.arb"], "保存") {
		t.Errorf("app_zh.arb:\n%s", names["app_zh.arb"])
	}
	if !strings.Contains(names["app_en.arb"], `"placeholders"`) {
		t.Errorf("template lacks placeholders:\n%s", names["app_en.arb"])
	}
	data, err := f.svc.ExportZip(f.ctx, f.p, rel)
	if err != nil {
		t.Fatal(err)
	}
	zr, err := zip.NewReader(bytes.NewReader(data), int64(len(data)))
	if err != nil || len(zr.File) != len(files)+1 {
		t.Fatalf("zip: %v %d", err, len(zr.File))
	}
}

func TestPublishBlockedByViolation(t *testing.T) {
	f := setup(t)
	id := f.keyID(t, "save")
	if _, _, err := f.svc.SaveTranslation(f.ctx, f.admin, f.p, id, "vi", "Lưu lại"); err != nil {
		t.Fatal(err)
	}
	if err := f.svc.SetConstraints(f.ctx, f.admin, f.p, id, "vi", tms.Constraints{MaxLength: ptr(4)}); err != nil {
		t.Fatal(err)
	}
	plan, err := f.svc.Preview(f.ctx, f.p)
	if err != nil || !plan.Blocked() || plan.Problems[0].Key != "save" || plan.Problems[0].Locale != "vi" {
		t.Fatalf("plan: %+v %v", plan, err)
	}
	var ve *service.ValidationError
	if _, err := f.svc.Publish(f.ctx, &f.admin, f.p, ""); !errors.As(err, &ve) {
		t.Fatalf("publish: %v", err)
	}
	if _, err := f.svc.LatestRelease(f.ctx, f.p); !errors.Is(err, service.ErrNotFound) {
		t.Fatalf("a blocked release exists: %v", err)
	}
}

func TestApprovePendingKeepsViolations(t *testing.T) {
	f := setup(t)
	save, hello := f.keyID(t, "save"), f.keyID(t, "hello")
	for id, text := range map[int64]string{save: "Lưu lại", hello: "Xin chào {name}"} {
		if _, _, err := f.svc.SaveTranslation(f.ctx, f.translator, f.p, id, "vi", text); err != nil {
			t.Fatal(err)
		}
	}
	if err := f.svc.SetConstraints(f.ctx, f.admin, f.p, save, "vi", tms.Constraints{MaxLength: ptr(4)}); err != nil {
		t.Fatal(err)
	}
	if _, _, err := f.svc.ApprovePending(f.ctx, &f.translator, f.p, "vi"); !errors.Is(err, service.ErrForbidden) {
		t.Fatalf("translator approved: %v", err)
	}
	approved, left, err := f.svc.ApprovePending(f.ctx, &f.admin, f.p, "vi")
	if err != nil || approved != 1 || left != 1 {
		t.Fatalf("approved %d, left %d, %v", approved, left, err)
	}
	if d, _ := f.svc.Detail(f.ctx, f.p, save, "vi"); d.History[0].Status != tms.StatusPending {
		t.Fatalf("violating text: %s", d.History[0].Status)
	}
}

func TestDelivery(t *testing.T) {
	f := setup(t)
	save := f.keyID(t, "save")
	if _, err := f.svc.Manifest(f.ctx, f.p); !errors.Is(err, service.ErrNotFound) {
		t.Fatalf("manifest before a release: %v", err)
	}
	f.svc.SaveTranslation(f.ctx, f.admin, f.p, save, "vi", "Lưu")
	f.svc.SaveTranslation(f.ctx, f.admin, f.p, save, "zh_Hans", "保存")
	if err := f.svc.SetDownloadable(f.ctx, &f.admin, f.p, "vi", true); err == nil {
		t.Fatal("offered an incomplete language")
	}
	f.svc.SaveTranslation(f.ctx, f.admin, f.p, f.keyID(t, "hello"), "vi", "Chào {name}")
	if err := f.svc.SetDownloadable(f.ctx, &f.admin, f.p, "vi", true); err != nil {
		t.Fatal(err)
	}
	if _, err := f.svc.Publish(f.ctx, &f.admin, f.p, ""); err != nil {
		t.Fatal(err)
	}
	m, err := f.svc.Manifest(f.ctx, f.p)
	if err != nil || m.Release != 1 || len(m.Languages) != 2 || m.Languages[0].Code != "en" || m.Languages[1].Code != "vi" || m.Languages[1].Percent != 100 {
		t.Fatalf("manifest: %+v %v", m, err)
	}
	vi, err := f.svc.BundleFile(f.ctx, f.p, 1, "vi")
	if err != nil {
		t.Fatal(err)
	}
	sum := sha256.Sum256(vi)
	if hex.EncodeToString(sum[:]) != m.Languages[1].SHA256 || len(vi) != m.Languages[1].Size {
		t.Fatal("the manifest doesn't match the bundle")
	}
	if want := "{\"locale\":\"vi\",\"release\":1,\"strings\":{\"hello\":\"Chào {name}\",\"save\":\"Lưu\"}}\n"; string(vi) != want {
		t.Fatalf("bundle: %s", vi)
	}
	if _, err := f.svc.BundleFile(f.ctx, f.p, 1, "zh_Hans"); !errors.Is(err, service.ErrNotFound) {
		t.Fatalf("served a language that isn't offered: %v", err)
	}

	// Text saved or approved after the release stays out until the next one.
	f.svc.SaveTranslation(f.ctx, f.admin, f.p, save, "vi", "Lưu lại")
	if again, _ := f.svc.BundleFile(f.ctx, f.p, 1, "vi"); !bytes.Equal(again, vi) {
		t.Fatalf("release 1 changed: %s", again)
	}
	if rel, err := f.svc.Publish(f.ctx, &f.admin, f.p, ""); err != nil || rel.Number != 2 {
		t.Fatalf("publish: %+v %v", rel, err)
	}

	// Going back publishes the old content under the next number.
	if _, err := f.svc.Republish(f.ctx, &f.admin, f.p, 2); err == nil {
		t.Fatal("republished the latest release")
	}
	rel, err := f.svc.Republish(f.ctx, &f.admin, f.p, 1)
	if err != nil || rel.Number != 3 {
		t.Fatalf("republish: %+v %v", rel, err)
	}
	if back, _ := f.svc.BundleFile(f.ctx, f.p, 3, "vi"); !strings.Contains(string(back), "\"Lưu\"") {
		t.Fatalf("release 3: %s", back)
	}
}

func TestImportTranslationsLinksSourceVersion(t *testing.T) {
	f := setup(t)
	id := f.keyID(t, "save")
	if err := f.svc.UpdateSource(f.ctx, f.admin, f.p, id, "Save all", ""); err != nil {
		t.Fatal(err)
	}
	res, err := f.svc.ImportTranslations(f.ctx, nil, f.p, "vi", []tms.ArbEntry{
		{Key: "save", Text: "Lưu", Source: "Save"}, // made from source v1
		{Key: "hello", Text: "Xin chào"},           // missing {name}: skipped
		{Key: "unknown", Text: "?"},                // not in project: skipped
	}, true)
	if err != nil {
		t.Fatal(err)
	}
	if res.Saved != 1 || res.Skipped != 2 {
		t.Fatalf("result: %+v", res)
	}
	d, _ := f.svc.Detail(f.ctx, f.p, id, "vi")
	if d.History[0].SourceVersion != 1 || d.State != service.StateOutdated {
		t.Fatalf("detail: %+v %s", d.History[0], d.State)
	}
	// re-importing the source keeps versions; changing it adds one
	res, err = f.svc.ImportSource(f.ctx, nil, f.p, []tms.ArbEntry{{Key: "save", Text: "Save all"}, {Key: "hello", Text: "Hi {name}"}, {Key: "new", Text: "New"}}, true)
	if err != nil || res.Created != 1 || res.Updated != 1 || res.Unchanged != 1 {
		t.Fatalf("source import: %+v %v", res, err)
	}
}

func TestLoginAndPermissions(t *testing.T) {
	f := setup(t)
	if _, _, _, err := f.svc.Login(f.ctx, "admin@example.com", "wrong"); err == nil {
		t.Fatal("wrong password accepted")
	}
	token, u, csrf, err := f.svc.Login(f.ctx, "ADMIN@example.com ", "admin-pass")
	if err != nil || u.Role != tms.RoleAdmin || csrf == "" {
		t.Fatalf("login: %v", err)
	}
	if got, gotCSRF, err := f.svc.Authenticate(f.ctx, token); err != nil || got.ID != u.ID || gotCSRF != csrf {
		t.Fatalf("authenticate: %v", err)
	}
	if err := f.svc.Logout(f.ctx, token); err != nil {
		t.Fatal(err)
	}
	if _, _, err := f.svc.Authenticate(f.ctx, token); err == nil {
		t.Fatal("session survived logout")
	}
	if _, err := f.svc.Users(f.ctx, f.translator); !errors.Is(err, service.ErrForbidden) {
		t.Fatalf("translator lists users: %v", err)
	}
}
