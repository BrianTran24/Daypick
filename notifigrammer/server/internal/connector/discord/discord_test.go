package discord

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/coder/websocket"
	"github.com/coder/websocket/wsjson"

	"github.com/daypick/notifigrammer/internal/connector"
)

func msg(id int64, kind int, replyTo string, mentions ...string) string {
	var m []string
	for _, u := range mentions {
		m = append(m, `{"id":"`+u+`"}`)
	}
	ref := "null"
	if replyTo != "" {
		ref = `{"author":{"id":"` + replyTo + `"}}`
	}
	return fmt.Sprintf(`{"id":"%d","channel_id":"55","type":%d,"author":{"id":"1","username":"an","global_name":"An"},"mentions":[%s],
		"referenced_message":%s,"timestamp":"2026-12-22T03:00:00.123000+00:00","content":"NOIDUNGBIMAT"}`, id, kind, strings.Join(m, ","), ref)
}

func client(t *testing.T, mux *http.ServeMux) *Client {
	mux.HandleFunc("GET /channels/55", func(w http.ResponseWriter, r *http.Request) {
		fmt.Fprint(w, `{"name":"backend","guild_id":"9"}`)
	})
	srv := httptest.NewServer(mux)
	t.Cleanup(srv.Close)
	c := New("test-only", []string{"55"})
	c.api = srv.URL
	return c
}

func summary(events []connector.Event) string {
	var out []string
	for _, e := range events {
		out = append(out, e.ExternalID+" "+e.Type+" "+strings.Join(e.Recipients, "+")+" "+e.ContextLabel)
	}
	return strings.Join(out, "\n")
}

func TestSyncPagesAndRateLimit(t *testing.T) {
	calls := 0
	mux := http.NewServeMux()
	mux.HandleFunc("GET /channels/55/messages", func(w http.ResponseWriter, r *http.Request) {
		calls++
		if calls == 1 {
			w.Header().Set("Retry-After", "0.01")
			w.WriteHeader(429)
			return
		}
		after, _ := strconv.ParseInt(r.FormValue("after"), 10, 64)
		const first, last = int64(1_000_000_000_000_000), int64(1_000_000_000_000_149)
		var rows []string
		for id := max(after+1, first); id <= last && len(rows) < 100; id++ {
			m := msg(id, 0, "")
			if id == last {
				m = msg(id, typeReply, "2", "2", "3")
			}
			rows = append([]string{m}, rows...) // newest first
		}
		fmt.Fprint(w, "["+strings.Join(rows, ",")+"]")
	})
	c := client(t, mux)
	events, next, err := c.Sync(context.Background(), connector.Request{Scope: "55", Cursor: json.RawMessage(`{"after":"999999999999999"}`)})
	if err != nil {
		t.Fatal(err)
	}
	if got, want := summary(events), "message:1000000000000149 replied 2 #backend\nmessage:1000000000000149 mentioned 3 #backend"; got != want {
		t.Fatalf("got\n%s\nwant\n%s", got, want)
	}
	if string(next) != `{"after":"1000000000000149"}` {
		t.Fatalf("cursor %s", next)
	}
	if b, _ := json.Marshal(events); strings.Contains(string(b), "NOIDUNGBIMAT") {
		t.Fatal("message text reached an event")
	}
}

func TestStartIsNow(t *testing.T) {
	var c cursor
	json.Unmarshal((&Client{}).Start(time.UnixMilli(epoch+1000)), &c)
	if c.After != strconv.Itoa(1000<<22) {
		t.Fatal(c.After)
	}
}

func TestGatewayResumesAndStopsOnFatalClose(t *testing.T) {
	type hello struct {
		Op int `json:"op"`
		D  struct {
			Session string `json:"session_id"`
			Seq     int64  `json:"seq"`
			Intents int    `json:"intents"`
		} `json:"d"`
	}
	var greetings []hello
	var addr string
	mux := http.NewServeMux()
	mux.HandleFunc("GET /gateway/bot", func(w http.ResponseWriter, r *http.Request) { fmt.Fprintf(w, `{"url":%q}`, addr) })
	mux.HandleFunc("GET /", func(w http.ResponseWriter, r *http.Request) {
		ws, err := websocket.Accept(w, r, nil)
		if err != nil {
			return
		}
		ctx := r.Context()
		text := func(s string) { ws.Write(ctx, websocket.MessageText, []byte(s)) }
		text(`{"op":10,"d":{"heartbeat_interval":60000}}`)
		var h hello
		if wsjson.Read(ctx, ws, &h) != nil {
			return
		}
		greetings = append(greetings, h)
		if len(greetings) > 1 {
			ws.Close(4004, "Authentication failed")
			return
		}
		text(fmt.Sprintf(`{"op":0,"s":1,"t":"READY","d":{"session_id":"abc","resume_gateway_url":%q}}`, addr))
		text(`{"op":0,"s":2,"t":"MESSAGE_CREATE","d":` + msg(7, 0, "", "2") + `}`)
		text(`{"op":0,"s":3,"t":"MESSAGE_CREATE","d":` + strings.Replace(msg(8, 0, "", "2"), `"55"`, `"66"`, 1) + `}`)
		text(`{"op":7,"d":null}`)
		ws.Read(ctx)
	})
	c := client(t, mux)
	addr = "ws" + strings.TrimPrefix(c.api, "http")
	ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
	defer cancel()
	var events []connector.Event
	err := c.Run(ctx, func(_ context.Context, e connector.Event) error { events = append(events, e); return nil })
	if websocket.CloseStatus(err) != 4004 {
		t.Fatalf("got %v, want to stop on 4004", err)
	}
	if got := summary(events); got != "message:7 mentioned 2 #backend" {
		t.Fatalf("events %q; the other channel must be ignored", got)
	}
	if greetings[0].Op != opIdentify || greetings[0].D.Intents != 513 || greetings[1].Op != opResume || greetings[1].D.Session != "abc" || greetings[1].D.Seq != 3 {
		t.Fatalf("greetings %+v", greetings)
	}
}
