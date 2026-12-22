package zentao

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/daypick/notifigrammer/internal/connector"
)

const marker = "NOIDUNGBIMAT"

// server answers the way ZenTao ALM 21.6.beta does, as observed on a real one.
type server struct {
	logins, pages int
	expired       bool
	kind          string            // requestType
	feed          map[string]string // dateGroups by date parameter, "" for the newest page
	bugs          map[string]string
}

func (s *server) start(t *testing.T) *Client {
	mux := http.NewServeMux()
	mux.HandleFunc("POST /api.php/v1/tokens", func(w http.ResponseWriter, r *http.Request) {
		var b map[string]string
		json.NewDecoder(r.Body).Decode(&b)
		if b["password"] != "test-only" {
			w.WriteHeader(400)
			fmt.Fprint(w, marker)
			return
		}
		s.logins++
		w.WriteHeader(201)
		fmt.Fprint(w, `{"token":"t"}`)
	})
	mux.HandleFunc("GET /api.php/v1/bugs/{id}", func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Token") != "t" {
			w.WriteHeader(401)
		} else if b := s.bugs[r.PathValue("id")]; b != "" {
			fmt.Fprint(w, b)
		} else {
			w.WriteHeader(400) // not 404
		}
	})
	page := func(w http.ResponseWriter, r *http.Request, date string) {
		if c, err := r.Cookie("zentaosid"); s.expired || err != nil || c.Value != "t" {
			s.expired = false
			w.Header().Set("Location", "/user-login.html")
			w.WriteHeader(302)
			return
		}
		s.pages++
		groups := s.feed[date]
		if groups == "" {
			groups = "[]"
		}
		data, _ := json.Marshal(`{"accountPairs":{"an":"An","binh":"Bình"},"dateGroups":` + groups + `}`)
		fmt.Fprintf(w, `{"status":"success","data":%s}`, data)
	}
	mux.HandleFunc("GET /{path}", func(w http.ResponseWriter, r *http.Request) {
		p := r.PathValue("path")
		switch {
		case r.FormValue("mode") == "getconfig":
			fmt.Fprintf(w, `{"version":"21.6.beta","requestType":%q}`, s.kind)
		case s.kind == "GET" && r.FormValue("m")+r.FormValue("f")+r.FormValue("t") == "companydynamicjson":
			page(w, r, r.FormValue("date"))
		case s.kind == "PATH_INFO" && p == "company-dynamic-all.json":
			page(w, r, "")
		case s.kind == "PATH_INFO" && strings.HasPrefix(p, "company-dynamic-all--0-"):
			page(w, r, strings.TrimSuffix(strings.TrimPrefix(p, "company-dynamic-all--0-"), "-next.json"))
		default:
			w.WriteHeader(404)
		}
	})
	srv := httptest.NewServer(mux)
	t.Cleanup(srv.Close)
	loc, _ := time.LoadLocation("Asia/Shanghai")
	return New(srv.URL+"/", "bot", "test-only", []string{"1"}, loc)
}

func entry(id int, object, objectID, product, actor, verb, date, extra string) string {
	return fmt.Sprintf(`{"id":%d,"objectType":%q,"objectID":%s,"product":%q,"actor":%q,"action":%q,"originalDate":%q,"date":"x","extra":%q,"comment":%q,"objectName":%q}`,
		id, object, objectID, product, actor, verb, date, extra, marker, marker)
}

func group(name string, entries ...string) string {
	return fmt.Sprintf(`{%q:[%s]}`, name, strings.Join(entries, ","))
}

func syncOnce(t *testing.T, c *Client, cur string) ([]connector.Event, cursor) {
	t.Helper()
	events, next, err := c.Sync(context.Background(), connector.Request{Scope: "all", Cursor: json.RawMessage(cur)})
	if err != nil {
		t.Fatal(err)
	}
	if b, _ := json.Marshal(events); strings.Contains(string(b)+string(next), marker) {
		t.Fatal("content from ZenTao reached an event or the cursor")
	}
	var out cursor
	if err := json.Unmarshal(next, &out); err != nil {
		t.Fatal(err)
	}
	return events, out
}

func lines(events []connector.Event) string {
	var got []string
	for _, e := range events {
		got = append(got, fmt.Sprintf("%s %s %s(%s)→%s %s %s", e.ExternalID, e.Type, e.SubjectID, e.SubjectLabel,
			strings.Join(e.Recipients, "+"), e.ObjectLabel, e.OccurredAt.UTC().Format("15:04")))
	}
	return strings.Join(got, "\n")
}

func TestSync(t *testing.T) {
	const d = "2026-12-21 10:00:00" // 02:00 UTC
	s := &server{kind: "PATH_INFO", bugs: map[string]string{
		"5": `{"id":5,"product":1,"productName":"Thanh toán","title":"` + marker + `","openedBy":{"account":"an"},"assignedTo":{"account":"chi"},
			"actions":[{"id":106,"actor":"An","history":[{"field":"assignedTo","new":"Bình"}]},{"id":107,"actor":"An","history":[{"field":"title","new":"` + marker + `"}]}]}`,
		"6": `{"id":6,"product":2,"openedBy":{"account":"an"},"assignedTo":{"account":"an"},"actions":[]}`,
		"8": `{"id":8,"product":1,"productName":"Thanh toán","openedBy":{"account":"an"},"assignedTo":{"account":"closed"},"actions":[]}`,
	}, feed: map[string]string{"": group("12/21",
		entry(110, "bug", "8", "1", "binh", "closed", d, ""),
		entry(109, "bug", "7", "1", "binh", "commented", d, ""), // unreadable bug
		entry(108, "bug", "6", ",2,", "binh", "commented", d, ""),
		entry(107, "bug", "5", "1", "an", "edited", d, ""),
		entry(106, "bug", "5", "1", "an", "edited", d, ""),
		entry(105, "bug", "5", "1", "chi", "resolved", d, "fixed"),
		entry(104, "bug", "5", "1", "binh", "commented", d, ""),
		entry(103, "bug", "5", ",1,2,", "an", "assigned", d, "binh"),
		entry(102, "bug", "5", "1", "an", "opened", d, ""),
		entry(101, "task", "5", "1", "an", "assigned", d, "binh"),
		entry(40, "bug", "5", "1", "an", "commented", d, ""))}}
	c := s.start(t)

	if events, cur := syncOnce(t, c, string(c.Start(time.Now()))); len(events) != 0 || !cur.Ready || cur.Last != 110 || len(cur.Seen) != 10 {
		t.Fatalf("the first sync must only note the position, got %d events and %+v", len(events), cur)
	}
	// 100 was seen; 101 and later were not.
	events, _ := syncOnce(t, c, `{"ready":true,"last":100,"seen":[100]}`)
	want := `action:103 assigned an(An)→binh Bug #5 02:00
action:104 commented binh(Bình)→chi+an Bug #5 02:00
action:105 resolved chi(chi)→an Bug #5 02:00
action:106 assigned an(An)→binh Bug #5 02:00
action:110 closed binh(Bình)→an Bug #8 02:00`
	if got := lines(events); got != want {
		t.Fatalf("got\n%s\nwant\n%s", got, want)
	}
	// An action that became visible after a later one is still found, and only that one.
	events, _ = syncOnce(t, c, `{"ready":true,"last":110,"seen":[101,102,103,105,106,107,108,109,110]}`)
	if got := lines(events); !strings.HasPrefix(got, "action:104 ") || len(events) != 1 {
		t.Fatalf("got\n%s", got)
	}

	s.expired = true
	if syncOnce(t, c, `{"ready":true,"last":110,"seen":[]}`); s.logins != 2 {
		t.Fatalf("%d logins after the session expired, want 2", s.logins)
	}
}

func TestPagesBackToTheCursor(t *testing.T) {
	loc, _ := time.LoadLocation("Asia/Shanghai")
	stamp := func(day int) string { return fmt.Sprint(time.Date(2026, 12, day, 12, 0, 0, 0, loc).Unix()) }
	for _, kind := range []string{"PATH_INFO", "GET"} {
		s := &server{kind: kind, bugs: map[string]string{"5": `{"product":1,"openedBy":{"account":"an"},"actions":[]}`}, feed: map[string]string{
			"":        group("a", entry(900, "bug", "5", "1", "binh", "commented", "2026-12-20 09:00:00", "")),
			stamp(20): group("b", entry(600, "bug", "5", "1", "binh", "commented", "2026-12-18 09:00:00", "")),
			stamp(18): group("c", entry(300, "bug", "5", "1", "binh", "commented", "2026-12-15 09:00:00", "")),
			stamp(15): group("d", entry(100, "bug", "5", "1", "binh", "commented", "2026-12-14 09:00:00", "")),
		}}
		events, cur := syncOnce(t, s.start(t), `{"ready":true,"last":400,"seen":[400]}`)
		if len(events) != 2 || cur.Last != 900 || s.pages != 3 {
			t.Fatalf("%s: %d events, cursor %+v, %d pages", kind, len(events), cur, s.pages)
		}
	}
}

func TestErrors(t *testing.T) {
	s := &server{kind: "PATH_INFO"}
	c := s.start(t)
	if events, cur := syncOnce(t, c, `{"ready":true,"last":7,"seen":[7]}`); len(events) != 0 || cur.Last != 7 {
		t.Fatalf("an empty feed moved the cursor to %+v", cur)
	}
	c = s.start(t)
	c.password = "wrong"
	if _, _, err := c.Sync(context.Background(), connector.Request{Cursor: c.Start(time.Now())}); err == nil || strings.Contains(err.Error(), marker) {
		t.Fatalf("got %v", err)
	}
}
