package api

import (
	"bufio"
	"context"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/jackc/pgx/v5"

	"github.com/daypick/notifigrammer/internal/connector"
	"github.com/daypick/notifigrammer/internal/feed"
	"github.com/daypick/notifigrammer/internal/grammar"
	"github.com/daypick/notifigrammer/internal/ingest"
	"github.com/daypick/notifigrammer/internal/runner"
	"github.com/daypick/notifigrammer/internal/secret"
	"github.com/daypick/notifigrammer/internal/sources"
	"github.com/daypick/notifigrammer/internal/store/storetest"
	"github.com/daypick/notifigrammer/internal/users"
)

func TestAPI(t *testing.T) {
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	pool := storetest.Fresh(t, "test_api")
	people := users.New(pool)
	if _, err := people.Import(ctx, strings.NewReader("\ufefflogin,name,locale,zentao\nan,An,vi,an\nbinh,Bình,en,binh\n")); err != nil {
		t.Fatal(err)
	}
	if _, err := people.Import(ctx, strings.NewReader("login,name,locale,zentao\nx,X,vi,an\n")); err == nil {
		t.Fatal("two people share an account")
	}
	an, _ := people.IssueToken(ctx, "an", time.Hour)
	binh, _ := people.IssueToken(ctx, "binh", time.Hour)
	expired, _ := people.IssueToken(ctx, "an", -time.Hour)
	if _, err := people.IssueToken(ctx, "nobody", time.Hour); err == nil {
		t.Fatal("token for nobody")
	}

	in := ingest.New(time.UTC)
	run := runner.New(pool, in, time.Minute)
	templates, err := grammar.Load(ctx, pool)
	if err != nil {
		t.Fatal(err)
	}
	hub := NewHub()
	listening, stop := context.WithCancel(ctx)
	defer stop()
	go hub.Listen(listening, pool)
	box, err := secret.New(make([]byte, 32))
	if err != nil {
		t.Fatal(err)
	}
	hookKey := strings.Repeat("x", 24)
	srv := httptest.NewServer((&Server{Pool: pool, Feed: feed.New(pool, templates), Users: people, Runner: run, Hub: hub,
		Sources: sources.New(pool, box, run, ""), ZentaoSecret: hookKey, Done: listening.Done()}).Handler())
	defer srv.Close()

	do := func(method, path, token, body string) (int, string) {
		t.Helper()
		req, _ := http.NewRequestWithContext(ctx, method, srv.URL+path, strings.NewReader(body))
		if token != "" {
			req.Header.Set("Authorization", "Bearer "+token)
		}
		res, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		defer res.Body.Close()
		b, _ := io.ReadAll(res.Body)
		return res.StatusCode, string(b)
	}
	expect := func(want int, method, path, token, body string) string {
		t.Helper()
		code, b := do(method, path, token, body)
		if code != want {
			t.Fatalf("%s %s: got %d %s, want %d", method, path, code, b, want)
		}
		return b
	}

	const base = "/api/v1/notifications"
	expect(200, "GET", "/healthz", "", "")
	for _, token := range []string{"", "wrong", expired} {
		expect(401, "GET", base, token, "")
		expect(401, "GET", base+"/stream", token, "")
	}
	expect(400, "GET", base+"?limit=101", an, "")
	expect(400, "GET", base+"?cursor=x", an, "")

	// The stream reports the count at once, then again when something arrives.
	req, _ := http.NewRequestWithContext(ctx, "GET", srv.URL+base+"/stream", nil)
	req.Header.Set("Authorization", "Bearer "+an)
	res, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	defer res.Body.Close()
	lines := bufio.NewScanner(res.Body)
	waitFor := func(want string) {
		t.Helper()
		for lines.Scan() {
			if lines.Text() == "data: "+want {
				return
			}
		}
		t.Fatalf("stream ended before %s: %v", want, lines.Err())
	}
	waitFor(`{"unread":0}`)
	if err := pgx.BeginFunc(ctx, pool, func(tx pgx.Tx) error {
		_, err := in.Ingest(ctx, tx, "zentao", ingest.ViaSync, []connector.Event{
			{ExternalID: "1", Type: "assigned", SubjectID: "binh", SubjectLabel: "Bình", ObjectLabel: "Bug #1", ContextLabel: "A", GroupOn: "bug:1", Target: map[string]string{"kind": "bug", "id": "1"}, Recipients: []string{"an"}, OccurredAt: time.Now()},
			{ExternalID: "2", Type: "assigned", SubjectID: "binh", SubjectLabel: "Bình", ObjectLabel: "Bug #2", ContextLabel: "A", GroupOn: "bug:2", Target: map[string]string{"kind": "bug", "id": "2"}, Recipients: []string{"an"}, OccurredAt: time.Now()},
		})
		return err
	}); err != nil {
		t.Fatal(err)
	}
	waitFor(`{"unread":2}`)

	var page struct {
		Items []feed.Item `json:"items"`
		Next  *string     `json:"next_cursor"`
	}
	json.Unmarshal([]byte(expect(200, "GET", base+"?limit=1", an, "")), &page)
	if len(page.Items) != 1 || page.Next == nil || page.Items[0].Segments[0] != (grammar.Segment{Role: "subject", Text: "Bình"}) {
		t.Fatalf("%+v", page)
	}
	id := *page.Next
	json.Unmarshal([]byte(expect(200, "GET", base+"?limit=1&cursor="+id, an, "")), &page)
	if len(page.Items) != 1 || page.Next != nil {
		t.Fatalf("second page %+v", page)
	}
	expect(404, "POST", base+"/"+id+"/read", binh, "")
	expect(204, "POST", base+"/"+id+"/read", an, "")
	waitFor(`{"unread":1}`)
	expect(400, "POST", base+"/read-all", an, "{}")
	expect(204, "POST", base+"/read-all", an, `{"up_to_id":`+id+`}`)
	if b := expect(200, "GET", base+"/unread-count", an, ""); strings.TrimSpace(b) != `{"unread":0}` {
		t.Fatal(b)
	}

	pool.Exec(ctx, "INSERT INTO sync_cursors (source_type, scope, cursor, next_run_at) VALUES ('zentao', '1', '{}', now() + interval '1 hour')")
	expect(401, "POST", "/webhooks/zentao/wrong", "", "{}")
	expect(202, "POST", "/webhooks/zentao/"+hookKey, "", `{"objectType":"bug","objectID":"7","product":",1,"}`)
	var due bool
	if err := pool.QueryRow(ctx, "SELECT next_run_at <= now() FROM sync_cursors").Scan(&due); err != nil || !due {
		t.Fatal(err, due)
	}

	if n, _ := people.RevokeTokens(ctx, "an"); n != 2 {
		t.Fatalf("revoked %d", n)
	}
	expect(401, "GET", base, an, "")
	stop() // open streams end, so the server can shut down
	for lines.Scan() {
	}
}
