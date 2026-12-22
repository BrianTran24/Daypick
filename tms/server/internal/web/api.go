package web

import (
	"crypto/ed25519"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"log"
	"net/http"
	"strconv"
	"strings"

	"github.com/daypick/tms/internal/service"
)

// The API the app uses. It needs no sign-in and only shows published texts.
//
//	GET  /api/v1/projects/{p}/latest                    the signed manifest of the latest release
//	GET  /api/v1/projects/{p}/releases/{n}/{locale}.json  one language of a release
//	POST /api/v1/projects/{p}/builds                    packaging reports which release an app carries
func (s *Server) apiRoutes(m *http.ServeMux) {
	m.HandleFunc("GET /api/v1/projects/{p}/latest", s.apiLatest)
	m.HandleFunc("GET /api/v1/projects/{p}/releases/{n}/{file}", s.apiBundle)
	m.HandleFunc("POST /api/v1/projects/{p}/builds", s.apiBuild)
}

// signedManifest carries the manifest as the exact text that was signed.
type signedManifest struct {
	Payload   string `json:"payload"`
	Signature string `json:"signature"` // Ed25519 over payload, base64
}

func (s *Server) apiLatest(w http.ResponseWriter, r *http.Request) {
	if s.key == nil {
		apiJSON(w, http.StatusServiceUnavailable, map[string]string{"error": "no signing key"})
		return
	}
	p, err := s.svc.Project(r.Context(), r.PathValue("p"))
	if err != nil {
		apiError(w, r, err)
		return
	}
	m, err := s.svc.Manifest(r.Context(), p)
	if err != nil {
		apiError(w, r, err)
		return
	}
	payload, err := json.Marshal(m)
	if err != nil {
		apiError(w, r, err)
		return
	}
	sum := sha256.Sum256(payload)
	etag := `"` + hex.EncodeToString(sum[:16]) + `"`
	w.Header().Set("ETag", etag)
	w.Header().Set("Cache-Control", "no-cache")
	if r.Header.Get("If-None-Match") == etag {
		w.WriteHeader(http.StatusNotModified)
		return
	}
	apiJSON(w, http.StatusOK, signedManifest{
		Payload:   string(payload),
		Signature: base64.StdEncoding.EncodeToString(ed25519.Sign(s.key, payload)),
	})
}

func (s *Server) apiBundle(w http.ResponseWriter, r *http.Request) {
	locale, ok := strings.CutSuffix(r.PathValue("file"), ".json")
	n, err := strconv.Atoi(r.PathValue("n"))
	if !ok || err != nil {
		apiError(w, r, service.ErrNotFound)
		return
	}
	p, err := s.svc.Project(r.Context(), r.PathValue("p"))
	if err != nil {
		apiError(w, r, err)
		return
	}
	data, err := s.svc.BundleFile(r.Context(), p, n, locale)
	if err != nil {
		apiError(w, r, err)
		return
	}
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.Header().Set("Cache-Control", "public, max-age=31536000, immutable")
	_, _ = w.Write(data)
}

func (s *Server) apiBuild(w http.ResponseWriter, r *http.Request) {
	token, ok := strings.CutPrefix(r.Header.Get("Authorization"), "Bearer ")
	if !ok || s.buildToken == "" || subtle.ConstantTimeCompare([]byte(token), []byte(s.buildToken)) != 1 {
		apiJSON(w, http.StatusUnauthorized, map[string]string{"error": "unauthorized"})
		return
	}
	var body struct {
		AppVersion string `json:"appVersion"`
		Release    int    `json:"release"`
	}
	if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, 4096)).Decode(&body); err != nil {
		apiJSON(w, http.StatusBadRequest, map[string]string{"error": "invalid JSON"})
		return
	}
	p, err := s.svc.Project(r.Context(), r.PathValue("p"))
	if err == nil {
		err = s.svc.RecordAppBuild(r.Context(), p, body.AppVersion, body.Release)
	}
	if err != nil {
		apiError(w, r, err)
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

func apiError(w http.ResponseWriter, r *http.Request, err error) {
	var se *service.Error
	switch {
	case errors.Is(err, service.ErrNotFound):
		apiJSON(w, http.StatusNotFound, map[string]string{"error": "not found"})
	case errors.As(err, &se):
		apiJSON(w, http.StatusBadRequest, map[string]string{"error": se.Message})
	default:
		log.Printf("%s %s: %v", r.Method, r.URL.Path, err)
		apiJSON(w, http.StatusInternalServerError, map[string]string{"error": "server error"})
	}
}

func apiJSON(w http.ResponseWriter, status int, v any) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.WriteHeader(status)
	enc := json.NewEncoder(w)
	enc.SetEscapeHTML(false)
	_ = enc.Encode(v)
}
