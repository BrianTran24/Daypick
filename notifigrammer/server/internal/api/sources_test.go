package api

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/daypick/notifigrammer/internal/feed"
	"github.com/daypick/notifigrammer/internal/grammar"
	"github.com/daypick/notifigrammer/internal/ingest"
	"github.com/daypick/notifigrammer/internal/runner"
	"github.com/daypick/notifigrammer/internal/secret"
	"github.com/daypick/notifigrammer/internal/sources"
	"github.com/daypick/notifigrammer/internal/store/storetest"
	"github.com/daypick/notifigrammer/internal/users"
)

const botWord, anWord = "bot-test-only", "an-test-only"

// fakeZentao knows the shared account "bot" and the person "an". newest is the last action.
func fakeZentao(t *testing.T, newest *atomic.Int64) *httptest.Server {
	mux := http.NewServeMux()
	mux.HandleFunc("POST /api.php/v1/tokens", func(w http.ResponseWriter, r *http.Request) {
		var b map[string]string
		json.NewDecoder(r.Body).Decode(&b)
		account := strings.ToLower(b["account"])
		if want := map[string]string{"bot": botWord, "an": anWord}[account]; want == "" || want != b["password"] {
			w.WriteHeader(400)
			return
		}
		w.WriteHeader(201)
		fmt.Fprintf(w, `{"token":%q}`, account)
	})
	mux.HandleFunc("GET /api.php/v1/user", func(w http.ResponseWriter, r *http.Request) {
		fmt.Fprintf(w, `{"profile":{"account":%q,"realname":"An Nguyễn"}}`, r.Header.Get("Token"))
	})
	mux.HandleFunc("GET /api.php/v1/products", func(w http.ResponseWriter, r *http.Request) {
		fmt.Fprint(w, `{"total":2,"products":[{"id":1,"name":"Dự án A"},{"id":2,"name":"Dự án B"}]}`)
	})
	mux.HandleFunc("GET /api.php/v1/bugs/12", func(w http.ResponseWriter, r *http.Request) {
		fmt.Fprint(w, `{"product":1,"productName":"Dự án A","openedBy":"binh","assignedTo":"an"}`)
	})
	mux.HandleFunc("GET /index.php", func(w http.ResponseWriter, r *http.Request) {
		fmt.Fprint(w, `{"requestType":"PATH_INFO"}`)
	})
	mux.HandleFunc("GET /company-dynamic-all.json", func(w http.ResponseWriter, r *http.Request) {
		data, _ := json.Marshal(fmt.Sprintf(`{"accountPairs":{"binh":"Bình"},"dateGroups":{"d":[{"id":%d,"objectType":"bug","objectID":12,
			"product":",1,","actor":"binh","action":"assigned","originalDate":"2026-12-22 10:00:00","extra":"an"},
			{"id":1,"objectType":"user","objectID":1,"actor":"binh","action":"login","originalDate":"2026-12-22 09:00:00"}]}}`, newest.Load()))
		fmt.Fprintf(w, `{"data":%s}`, data)
	})
	srv := httptest.NewServer(mux)
	t.Cleanup(srv.Close)
	return srv
}

func fakeDiscord(t *testing.T) *httptest.Server {
	mux := http.NewServeMux()
	answer := func(path, body string) {
		mux.HandleFunc("GET "+path, func(w http.ResponseWriter, r *http.Request) {
			if r.Header.Get("Authorization") != "Bot "+botWord {
				w.WriteHeader(401)
				return
			}
			fmt.Fprint(w, body)
		})
	}
	answer("/users/@me/guilds", `[{"id":"9","name":"Team"}]`)
	answer("/guilds/9/channels", `[{"id":"55","name":"backend","type":0},{"id":"56","name":"voice","type":2}]`)
	answer("/channels/55/messages", `[]`)
	answer("/users/77", `{"id":"77","username":"an","global_name":"An"}`)
	srv := httptest.NewServer(mux)
	t.Cleanup(srv.Close)
	return srv
}

type client struct {
	t    *testing.T
	base string
}

func (c client) do(want int, method, path, token, body string) string {
	c.t.Helper()
	req, _ := http.NewRequest(method, c.base+"/api/v1"+path, strings.NewReader(body))
	req.Header.Set("Authorization", "Bearer "+token)
	res, err := http.DefaultClient.Do(req)
	if err != nil {
		c.t.Fatal(err)
	}
	defer res.Body.Close()
	b, _ := io.ReadAll(res.Body)
	if res.StatusCode != want {
		c.t.Fatalf("%s %s: got %d %s, want %d", method, path, res.StatusCode, b, want)
	}
	if strings.Contains(string(b), botWord) || strings.Contains(string(b), anWord) {
		c.t.Fatalf("%s %s returned a secret", method, path)
	}
	return string(b)
}

func (c client) code(want, method, path, token, body string) {
	c.t.Helper()
	var out struct{ Code string }
	json.Unmarshal([]byte(c.do(422, method, path, token, body)), &out)
	if out.Code != want {
		c.t.Fatalf("%s %s: code %q, want %q", method, path, out.Code, want)
	}
}

func eventually(t *testing.T, what string, ok func() bool) {
	t.Helper()
	for range 200 {
		if ok() {
			return
		}
		time.Sleep(50 * time.Millisecond)
	}
	t.Fatal("never happened: " + what)
}

func count(t *testing.T, pool *pgxpool.Pool, sql string) (n int) {
	t.Helper()
	if err := pool.QueryRow(context.Background(), sql).Scan(&n); err != nil {
		t.Fatal(err)
	}
	return
}

func TestSourcesSetUpFromTheApp(t *testing.T) {
	ctx, cancel := context.WithCancel(context.Background())
	pool := storetest.Fresh(t, "test_sources")
	people := users.New(pool)
	for _, u := range []struct {
		login string
		admin bool
	}{{"boss", true}, {"an", false}, {"other", false}} {
		if err := people.Add(ctx, u.login, strings.ToUpper(u.login), "vi", u.admin); err != nil {
			t.Fatal(err)
		}
	}
	boss, _ := people.IssueToken(ctx, "boss", time.Hour)
	an, _ := people.IssueToken(ctx, "an", time.Hour)
	other, _ := people.IssueToken(ctx, "other", time.Hour)

	var newest atomic.Int64
	newest.Store(100)
	zen, disc := fakeZentao(t, &newest), fakeDiscord(t)
	box, _ := secret.New(make([]byte, 32))
	run := runner.New(pool, ingest.New(time.UTC), time.Second)
	conns := sources.New(pool, box, run, disc.URL)
	done := make(chan struct{})
	go func() { defer close(done); conns.Run(ctx) }()
	t.Cleanup(func() { cancel(); <-done })
	templates, _ := grammar.Load(ctx, pool)
	srv := httptest.NewServer((&Server{Pool: pool, Feed: feed.New(pool, templates), Users: people, Runner: run, Hub: NewHub(), Sources: conns, Done: ctx.Done()}).Handler())
	t.Cleanup(srv.Close)
	c := client{t, srv.URL}

	zentaoInput := func(address, password string) string {
		return fmt.Sprintf(`{"url":%q,"account":"bot","secret":%q,"watch":[{"id":"1","name":"Dự án A"}]}`, address, password)
	}
	if b := c.do(200, "GET", "/me", boss, ""); !strings.Contains(b, `"admin":true`) {
		t.Fatal(b)
	}
	for _, r := range [][2]string{{"PUT", "/sources/zentao"}, {"DELETE", "/sources/zentao"}, {"POST", "/sources/zentao/options"}} {
		c.do(403, r[0], r[1], an, zentaoInput(zen.URL, botWord))
	}
	c.code("source_missing", "PUT", "/sources/zentao/account", an, `{"account":"an","password":"x"}`)
	c.code("source_unknown", "PUT", "/sources/other", boss, zentaoInput(zen.URL, botWord))
	c.code("source_address", "PUT", "/sources/zentao", boss, zentaoInput("ftp://x", botWord))
	c.code("source_secret", "PUT", "/sources/zentao", boss, zentaoInput(zen.URL, ""))
	c.code("source_sign_in", "PUT", "/sources/zentao", boss, zentaoInput(zen.URL, "wrong"))
	c.code("source_unreachable", "PUT", "/sources/zentao", boss, zentaoInput("http://127.0.0.1:1", botWord))
	if b := c.do(200, "POST", "/sources/zentao/options", boss, zentaoInput(zen.URL+"/", botWord)); !strings.Contains(b, "Dự án B") {
		t.Fatal(b)
	}
	c.do(204, "PUT", "/sources/zentao", boss, zentaoInput(zen.URL+"/", botWord))

	// The secret is stored encrypted and only administrators see the settings.
	if n := count(t, pool, `SELECT count(*) FROM sources WHERE position('test-only'::bytea IN secret) > 0 OR settings::text LIKE '%test-only%'`); n != 0 {
		t.Fatal("secret stored in the clear")
	}
	if b := c.do(200, "GET", "/sources", an, ""); strings.Contains(b, zen.URL) || !strings.Contains(b, `"connected":true`) {
		t.Fatal(b)
	}
	if b := c.do(200, "GET", "/sources", boss, ""); !strings.Contains(b, zen.URL) {
		t.Fatal(b)
	}
	// It is reused for the same address only.
	c.do(204, "PUT", "/sources/zentao", boss, zentaoInput(zen.URL, ""))
	c.code("source_secret", "PUT", "/sources/zentao", boss, zentaoInput("http://elsewhere.test", ""))

	// A person proves their ZenTao account, once.
	c.code("source_sign_in", "PUT", "/sources/zentao/account", an, `{"account":"an","password":"wrong"}`)
	if b := c.do(200, "PUT", "/sources/zentao/account", an, fmt.Sprintf(`{"account":"AN","password":%q}`, anWord)); !strings.Contains(b, "An Nguyễn (an)") {
		t.Fatal(b)
	}
	c.code("source_taken", "PUT", "/sources/zentao/account", other, fmt.Sprintf(`{"account":"an","password":%q}`, anWord))

	// The running connector delivers what happens next, with a link and in the app's language.
	eventually(t, "first sync", func() bool {
		return count(t, pool, `SELECT count(*) FROM sync_cursors WHERE cursor->>'ready' = 'true'`) == 1
	})
	newest.Store(101)
	eventually(t, "notification", func() bool { return count(t, pool, "SELECT count(*) FROM notifications") == 1 })
	if b := c.do(200, "GET", "/notifications?locale=en", an, ""); !strings.Contains(b, zen.URL+"/bug-view-12.html") || !strings.Contains(b, " assigned ") {
		t.Fatal(b)
	}

	discordInput := func(token string) string {
		return fmt.Sprintf(`{"secret":%q,"watch":[{"id":"55","name":"Team / #backend"}]}`, token)
	}
	c.code("source_sign_in", "POST", "/sources/discord/options", boss, discordInput("wrong"))
	if b := c.do(200, "POST", "/sources/discord/options", boss, discordInput(botWord)); !strings.Contains(b, "Team / #backend") || strings.Contains(b, "voice") {
		t.Fatal(b)
	}
	c.code("source_denied", "PUT", "/sources/discord", boss, fmt.Sprintf(`{"secret":%q,"watch":[{"id":"99","name":"x"}]}`, botWord))
	c.do(204, "PUT", "/sources/discord", boss, discordInput(botWord))
	c.code("source_user", "PUT", "/sources/discord/account", an, `{"account":"78"}`)
	c.do(200, "PUT", "/sources/discord/account", an, `{"account":"77"}`)
	c.do(204, "DELETE", "/sources/discord/account", an, "")

	// Disconnecting leaves nothing of the source behind.
	c.do(204, "DELETE", "/sources/zentao", boss, "")
	time.Sleep(1500 * time.Millisecond) // a sync that was running must not write either
	if n := count(t, pool, `SELECT (SELECT count(*) FROM sources WHERE source_type = 'zentao') + (SELECT count(*) FROM notifications)
		+ (SELECT count(*) FROM source_identities) + (SELECT count(*) FROM sync_cursors WHERE source_type = 'zentao')`); n != 0 {
		t.Fatalf("%d rows left", n)
	}
}

func TestSecretBox(t *testing.T) {
	path := t.TempDir() + "/k/secret.key"
	a, err := secret.Open(path)
	if err != nil {
		t.Fatal(err)
	}
	sealed := a.Seal("zentao", "text")
	b, err := secret.Open(path)
	if err != nil {
		t.Fatal(err)
	}
	if s, err := b.Unseal("zentao", sealed); err != nil || s != "text" {
		t.Fatal(s, err)
	}
	if _, err := b.Unseal("discord", sealed); err == nil {
		t.Fatal("opened for another source")
	}
}
