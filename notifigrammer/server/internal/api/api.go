// Package api serves the notification feed and receives webhooks.
package api

import (
	"context"
	"crypto/subtle"
	"encoding/json"
	"errors"
	"fmt"
	"log"
	"net/http"
	"strconv"
	"strings"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/daypick/notifigrammer/internal/connector/zentao"
	"github.com/daypick/notifigrammer/internal/feed"
	"github.com/daypick/notifigrammer/internal/runner"
	"github.com/daypick/notifigrammer/internal/sources"
	"github.com/daypick/notifigrammer/internal/users"
)

const (
	keepAlive = 25 * time.Second
)

type Server struct {
	Pool    *pgxpool.Pool
	Feed    *feed.Feed
	Users   *users.Store
	Runner  *runner.Runner
	Hub     *Hub
	Sources *sources.Manager
	// ZentaoSecret is the last part of the webhook address. Empty turns the webhook off.
	ZentaoSecret string
	// Done ends open streams so the server can shut down.
	Done <-chan struct{}
}

func (s *Server) Handler() http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("GET /healthz", s.health)
	mux.HandleFunc("POST /webhooks/zentao/{secret}", s.zentao)
	mux.HandleFunc("GET /api/v1/notifications", s.auth(s.list))
	mux.HandleFunc("GET /api/v1/notifications/unread-count", s.auth(s.unread))
	mux.HandleFunc("GET /api/v1/notifications/stream", s.auth(s.stream))
	mux.HandleFunc("POST /api/v1/notifications/read-all", s.auth(s.readAll))
	mux.HandleFunc("POST /api/v1/notifications/{id}/read", s.auth(s.read))
	mux.HandleFunc("GET /api/v1/me", s.auth(s.me))
	mux.HandleFunc("GET /api/v1/sources", s.auth(s.sources))
	mux.HandleFunc("POST /api/v1/sources/{type}/options", s.admin(s.options))
	mux.HandleFunc("PUT /api/v1/sources/{type}", s.admin(s.saveSource))
	mux.HandleFunc("DELETE /api/v1/sources/{type}", s.admin(s.deleteSource))
	mux.HandleFunc("PUT /api/v1/sources/{type}/account", s.auth(s.link))
	mux.HandleFunc("DELETE /api/v1/sources/{type}/account", s.auth(s.unlink))
	return mux
}

func (s *Server) health(w http.ResponseWriter, r *http.Request) {
	ctx, cancel := context.WithTimeout(r.Context(), 2*time.Second)
	defer cancel()
	if err := s.Pool.Ping(ctx); err != nil {
		fail(w, http.StatusServiceUnavailable, "không kết nối được cơ sở dữ liệu")
		return
	}
	reply(w, map[string]string{"status": "ok"})
}

func (s *Server) zentao(w http.ResponseWriter, r *http.Request) {
	if s.ZentaoSecret == "" || subtle.ConstantTimeCompare([]byte(r.PathValue("secret")), []byte(s.ZentaoSecret)) != 1 {
		fail(w, http.StatusUnauthorized, "webhook không hợp lệ")
		return
	}
	// The body is not signed and may hold content, so it is not even read.
	if err := s.Runner.Nudge(r.Context(), zentao.Source); err != nil {
		log.Printf("webhook zentao: %v", err)
		fail(w, http.StatusServiceUnavailable, "chưa ghi nhận được")
		return
	}
	w.WriteHeader(http.StatusAccepted)
}

func (s *Server) auth(next func(http.ResponseWriter, *http.Request, users.User)) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		token, ok := strings.CutPrefix(r.Header.Get("Authorization"), "Bearer ")
		if !ok {
			fail(w, http.StatusUnauthorized, "cần đăng nhập")
			return
		}
		u, err := s.Users.ByToken(r.Context(), token)
		if errors.Is(err, users.ErrNotFound) {
			fail(w, http.StatusUnauthorized, "phiên không hợp lệ hoặc đã hết hạn")
			return
		} else if err != nil {
			broken(w, r, err)
			return
		}
		next(w, r, u)
	}
}

func (s *Server) list(w http.ResponseWriter, r *http.Request, u users.User) {
	q := r.URL.Query()
	limit, before := 30, int64(0)
	var err error
	if v := q.Get("limit"); v != "" {
		if limit, err = strconv.Atoi(v); err != nil || limit < 1 || limit > 100 {
			fail(w, http.StatusBadRequest, "limit phải từ 1 đến 100")
			return
		}
	}
	if v := q.Get("cursor"); v != "" {
		if before, err = strconv.ParseInt(v, 10, 64); err != nil || before < 1 {
			fail(w, http.StatusBadRequest, "cursor không hợp lệ")
			return
		}
	}
	locale := u.Locale
	if v := q.Get("locale"); v == "vi" || v == "en" || v == "zh" {
		locale = v // the app's own language
	}
	// One extra tells whether there is another page.
	items, err := s.Feed.List(r.Context(), u.ID, locale, before, limit+1, q.Get("unread") == "true")
	if err != nil {
		broken(w, r, err)
		return
	}
	link, err := s.Sources.Links(r.Context())
	if err != nil {
		broken(w, r, err)
		return
	}
	for i := range items {
		items[i].URL = link(items[i].Source, items[i].Target)
	}
	var next *string
	if len(items) > limit {
		items = items[:limit]
		c := strconv.FormatInt(items[limit-1].ID, 10)
		next = &c
	}
	reply(w, map[string]any{"items": items, "next_cursor": next})
}

func (s *Server) unread(w http.ResponseWriter, r *http.Request, u users.User) {
	n, err := s.Feed.Unread(r.Context(), u.ID)
	if err != nil {
		broken(w, r, err)
		return
	}
	reply(w, map[string]int{"unread": n})
}

func (s *Server) read(w http.ResponseWriter, r *http.Request, u users.User) {
	id, err := strconv.ParseInt(r.PathValue("id"), 10, 64)
	if err != nil {
		fail(w, http.StatusBadRequest, "id không hợp lệ")
		return
	}
	err = s.Feed.MarkRead(r.Context(), u.ID, id)
	if errors.Is(err, feed.ErrNotFound) {
		fail(w, http.StatusNotFound, err.Error())
		return
	} else if err != nil {
		broken(w, r, err)
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

func (s *Server) readAll(w http.ResponseWriter, r *http.Request, u users.User) {
	var body struct {
		UpTo int64 `json:"up_to_id"`
	}
	if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, 1024)).Decode(&body); err != nil || body.UpTo < 1 {
		fail(w, http.StatusBadRequest, "cần up_to_id")
		return
	}
	if err := s.Feed.MarkAllRead(r.Context(), u.ID, body.UpTo); err != nil {
		broken(w, r, err)
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

// stream tells the client when to reload. It carries no notification data, so a client that was
// away only has to reconnect and load the first page.
func (s *Server) stream(w http.ResponseWriter, r *http.Request, u users.User) {
	wake, cancel := s.Hub.subscribe(u.ID)
	defer cancel()
	w.Header().Set("Content-Type", "text/event-stream")
	w.Header().Set("Cache-Control", "no-store")
	w.Header().Set("X-Accel-Buffering", "no")
	out := http.NewResponseController(w)
	send := func() bool {
		n, err := s.Feed.Unread(r.Context(), u.ID)
		if err != nil {
			return false
		}
		fmt.Fprintf(w, "event: changed\ndata: {\"unread\":%d}\n\n", n)
		return out.Flush() == nil
	}
	tick := time.NewTicker(keepAlive)
	defer tick.Stop()
	for ok := send(); ok; {
		select {
		case <-r.Context().Done():
			return
		case <-s.Done:
			return
		case <-wake:
			ok = send()
		case <-tick.C:
			fmt.Fprint(w, ": ping\n\n")
			ok = out.Flush() == nil
		}
	}
}

func reply(w http.ResponseWriter, v any) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.Header().Set("Cache-Control", "no-store")
	json.NewEncoder(w).Encode(v)
}

func fail(w http.ResponseWriter, code int, msg string) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.WriteHeader(code)
	json.NewEncoder(w).Encode(map[string]string{"error": msg})
}

func broken(w http.ResponseWriter, r *http.Request, err error) {
	if r.Context().Err() == nil {
		log.Printf("%s %s: %v", r.Method, r.URL.Path, err)
	}
	fail(w, http.StatusInternalServerError, "lỗi máy chủ")
}
