package api

import (
	"encoding/json"
	"errors"
	"net/http"

	"github.com/daypick/notifigrammer/internal/sources"
	"github.com/daypick/notifigrammer/internal/users"
)

func (s *Server) me(w http.ResponseWriter, _ *http.Request, u users.User) {
	reply(w, map[string]any{"login": u.Login, "name": u.Name, "admin": u.Admin})
}

func (s *Server) sources(w http.ResponseWriter, r *http.Request, u users.User) {
	all, err := s.Sources.List(r.Context(), u.ID, u.Admin)
	if err != nil {
		broken(w, r, err)
		return
	}
	reply(w, map[string]any{"sources": all})
}

func (s *Server) options(w http.ResponseWriter, r *http.Request, _ users.User) {
	var in sources.Input
	if !body(w, r, &in) {
		return
	}
	all, err := s.Sources.Options(r.Context(), r.PathValue("type"), in)
	if err != nil {
		explain(w, r, err)
		return
	}
	reply(w, map[string]any{"options": all})
}

func (s *Server) saveSource(w http.ResponseWriter, r *http.Request, u users.User) {
	var in sources.Input
	if !body(w, r, &in) {
		return
	}
	explain(w, r, s.Sources.Save(r.Context(), u.ID, r.PathValue("type"), in))
}

func (s *Server) deleteSource(w http.ResponseWriter, r *http.Request, _ users.User) {
	explain(w, r, s.Sources.Delete(r.Context(), r.PathValue("type")))
}

func (s *Server) link(w http.ResponseWriter, r *http.Request, u users.User) {
	var in struct{ Account, Password string }
	if !body(w, r, &in) {
		return
	}
	label, err := s.Sources.Link(r.Context(), u.ID, r.PathValue("type"), in.Account, in.Password)
	if err != nil {
		explain(w, r, err)
		return
	}
	reply(w, map[string]string{"account": label})
}

func (s *Server) unlink(w http.ResponseWriter, r *http.Request, u users.User) {
	explain(w, r, s.Sources.Unlink(r.Context(), u.ID, r.PathValue("type")))
}

func (s *Server) admin(next func(http.ResponseWriter, *http.Request, users.User)) http.HandlerFunc {
	return s.auth(func(w http.ResponseWriter, r *http.Request, u users.User) {
		if !u.Admin {
			fail(w, http.StatusForbidden, "chỉ người quản trị được làm việc này")
			return
		}
		next(w, r, u)
	})
}

func body(w http.ResponseWriter, r *http.Request, out any) bool {
	if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, 64<<10)).Decode(out); err != nil {
		fail(w, http.StatusBadRequest, "dữ liệu gửi lên không hợp lệ")
		return false
	}
	return true
}

// explain answers 204 for nil, a coded 422 for what the person can fix, and 500 otherwise.
func explain(w http.ResponseWriter, r *http.Request, err error) {
	var p *sources.Problem
	switch {
	case err == nil:
		w.WriteHeader(http.StatusNoContent)
	case errors.As(err, &p):
		w.Header().Set("Content-Type", "application/json; charset=utf-8")
		w.WriteHeader(http.StatusUnprocessableEntity)
		json.NewEncoder(w).Encode(map[string]string{"error": p.Message, "code": p.Code})
	default:
		broken(w, r, err)
	}
}
