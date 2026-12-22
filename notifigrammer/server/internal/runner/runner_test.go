package runner

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/daypick/notifigrammer/internal/connector"
	"github.com/daypick/notifigrammer/internal/feed"
	"github.com/daypick/notifigrammer/internal/grammar"
	"github.com/daypick/notifigrammer/internal/ingest"
	"github.com/daypick/notifigrammer/internal/store/storetest"
	"github.com/daypick/notifigrammer/internal/users"
)

var ctx = context.Background()

type fake struct {
	sync func(connector.Request) ([]connector.Event, error)
}

func (f fake) Source() string                  { return "zentao" }
func (f fake) Scopes() []string                { return []string{"1"} }
func (f fake) Start(time.Time) json.RawMessage { return json.RawMessage(`{"n":0}`) }
func (f fake) Sync(_ context.Context, r connector.Request) ([]connector.Event, json.RawMessage, error) {
	ev, err := f.sync(r)
	return ev, json.RawMessage(`{"n":1}`), err
}

var day = time.Date(2026, 12, 22, 3, 0, 0, 0, time.UTC)

func comment(id int, by string, bug string, to ...string) connector.Event {
	return connector.Event{ExternalID: fmt.Sprint("action:", id), Type: "commented", SubjectID: by, SubjectLabel: strings.ToUpper(by),
		ObjectLabel: "Bug #" + bug, ContextLabel: "Dự án A", Target: map[string]string{"kind": "bug", "id": bug},
		GroupOn: "bug:" + bug, Recipients: to, OccurredAt: day}
}

func setup(t *testing.T) (*pgxpool.Pool, *Runner, *feed.Feed, map[string]int64) {
	pool := storetest.Fresh(t, "test_runner")
	if _, err := users.New(pool).Import(ctx, strings.NewReader("login,name,locale,zentao\na,An,vi,an\nb,Bình,en,binh\nc,Chi,zh,chi\nd,Dũng,vi,dung\n")); err != nil {
		t.Fatal(err)
	}
	ids := map[string]int64{}
	rows, _ := pool.Query(ctx, "SELECT auth_subject, id FROM users")
	var login string
	var id int64
	if _, err := pgx.ForEachRow(rows, []any{&login, &id}, func() error { ids[login] = id; return nil }); err != nil {
		t.Fatal(err)
	}
	templates, err := grammar.Load(ctx, pool)
	if err != nil {
		t.Fatal(err)
	}
	r := New(pool, ingest.New(time.UTC), time.Minute)
	if err := r.addScopes(ctx, fake{}); err != nil {
		t.Fatal(err)
	}
	return pool, r, feed.New(pool, templates), ids
}

func ingestAll(t *testing.T, pool *pgxpool.Pool, via string, events ...connector.Event) (n int) {
	t.Helper()
	if err := pgx.BeginFunc(ctx, pool, func(tx pgx.Tx) (err error) {
		n, err = ingest.New(time.UTC).Ingest(ctx, tx, "zentao", via, events)
		return
	}); err != nil {
		t.Fatal(err)
	}
	return
}

func sentence(it feed.Item) string {
	var b strings.Builder
	for _, s := range it.Segments {
		b.WriteString(s.Text)
	}
	return b.String()
}

func TestSameEventFromBothPathsIsStoredOnce(t *testing.T) {
	pool, _, _, _ := setup(t)
	var wg sync.WaitGroup
	total := make(chan int, 20)
	for i := range 20 {
		wg.Go(func() {
			total <- ingestAll(t, pool, []string{"stream", "sync"}[i%2], comment(1, "chi", "7", "an", "binh"))
		})
	}
	wg.Wait()
	close(total)
	sum := 0
	for n := range total {
		sum += n
	}
	if sum != 2 {
		t.Fatalf("stored %d, want one per recipient", sum)
	}
}

func TestIngestRecipients(t *testing.T) {
	pool, _, _, _ := setup(t)
	// The author, an unmapped account and a repeated one.
	if n := ingestAll(t, pool, "sync", comment(1, "chi", "7", "chi", "ghost", "an", "an")); n != 1 {
		t.Fatalf("stored %d, want 1", n)
	}
	bad := comment(2, "chi", strings.Repeat("9", 300), "an")
	long := comment(3, "chi", "8", "an")
	long.SubjectLabel, long.ContextLabel = strings.Repeat("ộ", 200), "a\x00\nb\xff"
	if n := ingestAll(t, pool, "sync", bad, long); n != 1 {
		t.Fatalf("stored %d, want only the valid event", n)
	}
}

func TestGroupedSentences(t *testing.T) {
	pool, _, f, ids := setup(t)
	check := func(login, locale, want string, events int) {
		t.Helper()
		items, err := f.List(ctx, ids[login], locale, 0, 10, false)
		if err != nil || len(items) != 1 {
			t.Fatalf("%v, %d groups", err, len(items))
		}
		if got := sentence(items[0]); got != want || items[0].Events != events {
			t.Fatalf("got %q (%d events), want %q (%d)", got, items[0].Events, want, events)
		}
	}
	for i := range 5 {
		ingestAll(t, pool, "sync", comment(i, "binh", "7", "an"))
	}
	check("a", "vi", "BINH đã bình luận về Bug #7 trong Dự án A", 5)
	ingestAll(t, pool, "sync", comment(10, "chi", "7", "an"))
	check("a", "en", "CHI and BINH commented on Bug #7 in Dự án A", 6)
	ingestAll(t, pool, "sync", comment(11, "x", "7", "an"))
	check("a", "zh", "X 等 3 人在 Dự án A 评论了 Bug #7", 7)
	check("a", "vi", "X và 2 người khác đã bình luận về Bug #7 trong Dự án A", 7)
}

func TestFeedPagesReadStateAndOwnership(t *testing.T) {
	pool, _, f, ids := setup(t)
	an, binh := ids["a"], ids["b"]
	for i := range 5 {
		ingestAll(t, pool, "sync", comment(i, "chi", fmt.Sprint(i), "an"))
	}
	first, _ := f.List(ctx, an, "vi", 0, 3, false)
	// Something new, and activity in a group from page two, arrive between pages.
	ingestAll(t, pool, "sync", comment(20, "chi", "99", "an"), comment(21, "dung", "0", "an"))
	second, _ := f.List(ctx, an, "vi", first[2].ID, 3, false)
	seen := map[string]bool{}
	for _, it := range append(first, second...) {
		if seen[string(it.Target)] {
			t.Fatalf("%s appears twice", it.Target)
		}
		seen[string(it.Target)] = true
	}

	// The group of bug 0 now has two events; reading up to the first leaves the second unread.
	var old int64
	if err := pool.QueryRow(ctx, "SELECT min(id) FROM notifications WHERE object_label = 'Bug #0'").Scan(&old); err != nil {
		t.Fatal(err)
	}
	if err := f.MarkRead(ctx, binh, old); !errors.Is(err, feed.ErrNotFound) {
		t.Fatalf("someone else marked it: %v", err)
	}
	if err := f.MarkRead(ctx, an, old); err != nil {
		t.Fatal(err)
	}
	all, _ := f.List(ctx, an, "vi", 0, 10, false)
	if all[0].Unread != 1 || all[0].Events != 2 {
		t.Fatalf("unread %d of %d, want 1 of 2", all[0].Unread, all[0].Events)
	}
	if err := f.MarkAllRead(ctx, an, all[1].ID); err != nil {
		t.Fatal(err)
	}
	if n, _ := f.Unread(ctx, an); n != 1 {
		t.Fatalf("%d unread groups, want the newest only", n)
	}
	if items, _ := f.List(ctx, an, "vi", 0, 10, true); len(items) != 1 {
		t.Fatalf("unread filter returned %d", len(items))
	}
	if items, _ := f.List(ctx, binh, "vi", 0, 10, false); len(items) != 0 {
		t.Fatal("sees someone else's feed")
	}
}

func cursorState(t *testing.T, pool *pgxpool.Pool) (cursor, status string, failures int, wait float64) {
	t.Helper()
	if err := pool.QueryRow(ctx, "SELECT cursor::text, last_status, failures, extract(epoch FROM next_run_at - now())::float8 FROM sync_cursors").
		Scan(&cursor, &status, &failures, &wait); err != nil {
		t.Fatal(err)
	}
	return
}

func TestNudgeDuringSyncIsNotLost(t *testing.T) {
	pool, r, _, _ := setup(t)
	if err := r.Nudge(ctx, "zentao"); err != nil {
		t.Fatal(err)
	}
	c := fake{func(connector.Request) ([]connector.Event, error) {
		return nil, r.Nudge(ctx, "zentao")
	}}
	if ran, err := r.syncDue(ctx, c); !ran || err != nil {
		t.Fatal(ran, err)
	}
	if _, _, _, wait := cursorState(t, pool); wait > 2 {
		t.Fatalf("next in %.0fs, want soon", wait)
	}
	pool.Exec(ctx, "UPDATE sync_cursors SET next_run_at = now()")
	r.syncDue(ctx, fake{func(connector.Request) ([]connector.Event, error) { return nil, nil }})
	if _, _, _, wait := cursorState(t, pool); wait < 50 {
		t.Fatalf("next in %.0fs, want the normal schedule", wait)
	}
}

func TestFailureKeepsCursorAndBacksOff(t *testing.T) {
	pool, r, _, _ := setup(t)
	down := fake{func(connector.Request) ([]connector.Event, error) { return nil, errors.New("ZenTao trả mã 500") }}
	last := 0.0
	for i := range 7 {
		pool.Exec(ctx, "UPDATE sync_cursors SET next_run_at = now()")
		if _, err := r.syncDue(ctx, down); err != nil {
			t.Fatal(err)
		}
		cursor, status, failures, wait := cursorState(t, pool)
		if cursor != `{"n": 0}` || status != "failed" || failures != i+1 || wait < last || wait > 1800 {
			t.Fatalf("cursor %s status %s failures %d wait %.0f", cursor, status, failures, wait)
		}
		last = wait - 1
	}
	r.Nudge(ctx, "zentao")
	if _, _, _, wait := cursorState(t, pool); wait < 60 {
		t.Fatal("a webhook bypassed the backoff")
	}
	pool.Exec(ctx, "UPDATE sync_cursors SET next_run_at = now()")
	r.syncDue(ctx, fake{func(connector.Request) ([]connector.Event, error) {
		return []connector.Event{comment(1, "chi", "7", "an")}, nil
	}})
	if cursor, status, failures, _ := cursorState(t, pool); cursor != `{"n": 1}` || status != "ok" || failures != 0 {
		t.Fatalf("did not recover: %s %s %d", cursor, status, failures)
	}
}

func TestOnlyOneServerLeads(t *testing.T) {
	_, r, _, _ := setup(t)
	running := make(chan struct{}, 10)
	c := fake{func(connector.Request) ([]connector.Event, error) { running <- struct{}{}; return nil, nil }}
	ctx, cancel := context.WithCancel(ctx)
	done := make(chan error)
	go func() { done <- r.lead(ctx, c) }()
	<-running
	if err := r.lead(ctx, c); err != nil { // returns at once: the lock is taken
		t.Fatal(err)
	}
	cancel()
	<-done
	ctx, cancel = context.WithTimeout(context.Background(), 200*time.Millisecond)
	defer cancel()
	start := time.Now()
	r.lead(ctx, c)
	if time.Since(start) < 150*time.Millisecond {
		t.Fatal("the lock was not released")
	}
}

func TestRetention(t *testing.T) {
	pool, r, _, _ := setup(t)
	ingestAll(t, pool, "sync", comment(1, "chi", "1", "an"), comment(2, "chi", "2", "an"), comment(3, "chi", "3", "an"))
	pool.Exec(ctx, "UPDATE notifications SET created_at = now() - interval '91 days' WHERE object_label <> 'Bug #3'")
	if n, err := r.deleteOlder(ctx, 90*24*time.Hour, 5000); n != 2 || err != nil {
		t.Fatal(n, err)
	}
}

// TestSizeAndSpeed checks the RFC's storage and latency targets on a realistic volume.
func TestSizeAndSpeed(t *testing.T) {
	if testing.Short() {
		t.Skip()
	}
	pool, _, f, ids := setup(t)
	const rows = 200_000
	if _, err := pool.Exec(ctx, `INSERT INTO users (auth_subject, display_name) SELECT 'u' || i, 'U' || i FROM generate_series(1, 1000) i`); err != nil {
		t.Fatal(err)
	}
	if _, err := pool.Exec(ctx, `INSERT INTO notifications (recipient_id, source_type, external_id, event_type, subject_id, subject_label,
			object_label, context_label, target_ref, group_key, ingested_via, occurred_at)
		SELECT CASE WHEN i % 10 = 0 THEN $1 ELSE 5 + i % 1000 END, 'zentao', 'action:' || i, 'commented', 'user' || i % 50, 'Nguyễn Văn ' || i % 50,
			'Bug #' || i % 9000, 'Dự án thanh toán', jsonb_build_object('kind', 'bug', 'id', (i % 9000)::text),
			'zentao:commented:bug:' || i % 9000 || ':2026-12-' || lpad((1 + i % 28)::text, 2, '0'), 'sync', now()
		FROM generate_series(1, $2::int) i`, ids["a"], rows); err != nil {
		t.Fatal(err)
	}
	pool.Exec(ctx, "VACUUM ANALYZE notifications")
	var bytes float64
	if err := pool.QueryRow(ctx, "SELECT pg_total_relation_size('notifications')::float8 / $1::int", rows).Scan(&bytes); err != nil {
		t.Fatal(err)
	}
	start := time.Now()
	if items, err := f.List(ctx, ids["a"], "vi", 0, 30, false); err != nil || len(items) != 30 {
		t.Fatal(err, len(items))
	}
	took := time.Since(start)
	t.Logf("%.0f bytes per row with indexes; first page of a person with %d rows: %s", bytes, rows/10, took)
	if bytes > 500 || took > 200*time.Millisecond {
		t.Errorf("over the RFC target of 500 bytes or 200 ms")
	}
}
