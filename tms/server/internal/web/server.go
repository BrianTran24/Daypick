// Package web is the browser interface of the TMS: server-rendered pages for translators and
// operators, with sessions, CSRF protection and flash messages.
package web

import (
	"context"
	"crypto/ed25519"
	"crypto/subtle"
	"embed"
	"encoding/base64"
	"errors"
	"html/template"
	"io/fs"
	"log"
	"net/http"
	"net/url"
	"strings"
	"time"

	"github.com/daypick/tms/internal/service"
	"github.com/daypick/tms/internal/tms"
)

//go:embed templates/*.html
var templateFS embed.FS

//go:embed static
var staticFS embed.FS

const (
	sessionCookie = "tms_session"
	flashCookie   = "tms_flash"
	sessionTTL    = 14 * 24 * time.Hour
)

// Server serves the web interface.
type Server struct {
	svc    *service.Service
	pages  map[string]*template.Template
	secure bool // set the Secure flag on cookies (behind HTTPS)
	mux    *http.ServeMux

	key        ed25519.PrivateKey
	buildToken string
}

// Options configures the server.
type Options struct {
	SecureCookies bool               // the site is served over HTTPS
	SigningKey    ed25519.PrivateKey // signs what the app downloads; without it the app gets nothing
	BuildToken    string             // lets the packaging script record app builds; empty turns that off
}

// New builds the server.
func New(svc *service.Service, o Options) (*Server, error) {
	s := &Server{svc: svc, secure: o.SecureCookies, key: o.SigningKey, buildToken: o.BuildToken, pages: map[string]*template.Template{}}
	names, err := fs.Glob(templateFS, "templates/*.html")
	if err != nil {
		return nil, err
	}
	for _, name := range names {
		base := strings.TrimSuffix(strings.TrimPrefix(name, "templates/"), ".html")
		if base == "layout" {
			continue
		}
		t, err := template.New("layout.html").Funcs(funcs).ParseFS(templateFS, "templates/layout.html", name)
		if err != nil {
			return nil, err
		}
		s.pages[base] = t
	}
	s.routes()
	return s, nil
}

func (s *Server) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("X-Content-Type-Options", "nosniff")
	w.Header().Set("X-Frame-Options", "DENY")
	w.Header().Set("Referrer-Policy", "same-origin")
	w.Header().Set("Content-Security-Policy", "default-src 'self'; img-src 'self' data:; style-src 'self'; script-src 'self'; form-action 'self'; frame-ancestors 'none'")
	s.mux.ServeHTTP(w, r)
}

type ctxKey int

const (
	userKey ctxKey = iota
	csrfKey
)

func currentUser(r *http.Request) (tms.User, bool) {
	u, ok := r.Context().Value(userKey).(tms.User)
	return u, ok
}

func csrfToken(r *http.Request) string {
	t, _ := r.Context().Value(csrfKey).(string)
	return t
}

// handler is a page handler that has a signed-in user.
type handler func(w http.ResponseWriter, r *http.Request, u tms.User) error

// auth requires a session and, for anything but GET and HEAD, a valid CSRF token.
func (s *Server) auth(h handler) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		c, err := r.Cookie(sessionCookie)
		if err != nil {
			s.toLogin(w, r)
			return
		}
		u, csrf, err := s.svc.Authenticate(r.Context(), c.Value)
		if err != nil {
			s.clearCookie(w, sessionCookie)
			s.toLogin(w, r)
			return
		}
		if r.Method != http.MethodGet && r.Method != http.MethodHead {
			if err := r.ParseMultipartForm(16 << 20); err != nil && !errors.Is(err, http.ErrNotMultipart) {
				http.Error(w, "Yêu cầu không hợp lệ.", http.StatusBadRequest)
				return
			}
			got := r.PostFormValue("csrf")
			if got == "" {
				got = r.Header.Get("X-CSRF-Token")
			}
			if subtle.ConstantTimeCompare([]byte(got), []byte(csrf)) != 1 {
				http.Error(w, "Phiên làm việc đã hết hạn hoặc biểu mẫu không hợp lệ. Hãy tải lại trang.", http.StatusForbidden)
				return
			}
		}
		ctx := context.WithValue(context.WithValue(r.Context(), userKey, u), csrfKey, csrf)
		r = r.WithContext(ctx)
		if err := h(w, r, u); err != nil {
			s.fail(w, r, err)
		}
	}
}

func (s *Server) toLogin(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet {
		http.Error(w, "Hãy đăng nhập lại.", http.StatusUnauthorized)
		return
	}
	http.Redirect(w, r, "/login?next="+url.QueryEscape(r.URL.RequestURI()), http.StatusSeeOther)
}

// fail shows an error. Errors meant for the user go back to the page they came from as a flash.
func (s *Server) fail(w http.ResponseWriter, r *http.Request, err error) {
	var se *service.Error
	var ve *service.ValidationError
	switch {
	case errors.Is(err, service.ErrNotFound):
		http.Error(w, "Không tìm thấy.", http.StatusNotFound)
	case errors.Is(err, service.ErrForbidden):
		http.Error(w, err.Error(), http.StatusForbidden)
	case errors.As(err, &se), errors.As(err, &ve):
		if r.Method == http.MethodGet {
			http.Error(w, err.Error(), http.StatusBadRequest)
			return
		}
		s.flash(w, "error", err.Error())
		http.Redirect(w, r, back(r), http.StatusSeeOther)
	default:
		log.Printf("%s %s: %v", r.Method, r.URL.Path, err)
		http.Error(w, "Lỗi máy chủ. Xem nhật ký của server.", http.StatusInternalServerError)
	}
}

// back is the page a form came from, when it is on this site.
func back(r *http.Request) string {
	if to := r.PostFormValue("back"); strings.HasPrefix(to, "/") && !strings.HasPrefix(to, "//") {
		return to
	}
	if ref, err := url.Parse(r.Referer()); err == nil && ref.Host == r.Host && ref.Path != "" {
		return ref.RequestURI()
	}
	return "/"
}

func (s *Server) setCookie(w http.ResponseWriter, name, value string, ttl time.Duration) {
	http.SetCookie(w, &http.Cookie{Name: name, Value: value, Path: "/", HttpOnly: true, Secure: s.secure,
		SameSite: http.SameSiteLaxMode, Expires: time.Now().Add(ttl)})
}

func (s *Server) clearCookie(w http.ResponseWriter, name string) {
	http.SetCookie(w, &http.Cookie{Name: name, Value: "", Path: "/", HttpOnly: true, Secure: s.secure, MaxAge: -1})
}

type flashMsg struct{ Kind, Text string }

func (s *Server) flash(w http.ResponseWriter, kind, text string) {
	s.setCookie(w, flashCookie, base64.RawURLEncoding.EncodeToString([]byte(kind+"\x00"+text)), time.Minute)
}

func (s *Server) takeFlash(w http.ResponseWriter, r *http.Request) *flashMsg {
	c, err := r.Cookie(flashCookie)
	if err != nil {
		return nil
	}
	s.clearCookie(w, flashCookie)
	raw, err := base64.RawURLEncoding.DecodeString(c.Value)
	if err != nil {
		return nil
	}
	kind, text, ok := strings.Cut(string(raw), "\x00")
	if !ok {
		return nil
	}
	return &flashMsg{kind, text}
}

// page is what every template gets.
type page struct {
	Title   string
	Section string
	User    *tms.User
	Project *tms.Project
	Locales []tms.Locale
	CSRF    string
	Flash   *flashMsg
	Path    string
	Data    any
}

func (s *Server) render(w http.ResponseWriter, r *http.Request, name string, p page) error {
	t, ok := s.pages[name]
	if !ok {
		return errors.New("no template " + name)
	}
	if u, ok := currentUser(r); ok {
		p.User = &u
	}
	p.CSRF = csrfToken(r)
	p.Flash = s.takeFlash(w, r)
	p.Path = r.URL.RequestURI()
	if p.Project != nil && p.Locales == nil {
		p.Locales, _ = s.svc.Locales(r.Context(), *p.Project)
	}
	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	w.Header().Set("Cache-Control", "no-store")
	return t.Execute(w, p)
}
