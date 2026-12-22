package web

import (
	"errors"
	"fmt"
	"io"
	"io/fs"
	"net/http"
	"net/url"
	"sort"
	"strconv"
	"strings"

	"github.com/daypick/tms/internal/service"
	"github.com/daypick/tms/internal/tms"
)

func (s *Server) routes() {
	m := http.NewServeMux()
	static, _ := fs.Sub(staticFS, "static")
	m.Handle("GET /static/", http.StripPrefix("/static/", http.FileServer(http.FS(static))))
	m.HandleFunc("GET /healthz", func(w http.ResponseWriter, r *http.Request) { io.WriteString(w, "ok") })

	s.apiRoutes(m)
	m.HandleFunc("GET /login", s.loginPage)
	m.HandleFunc("POST /login", s.login)
	m.HandleFunc("POST /logout", s.auth(s.logout))
	m.HandleFunc("GET /{$}", s.auth(s.home))
	m.HandleFunc("GET /account", s.auth(s.account))
	m.HandleFunc("POST /account/password", s.auth(s.changePassword))

	m.HandleFunc("GET /users", s.auth(s.users))
	m.HandleFunc("POST /users", s.auth(s.createUser))
	m.HandleFunc("GET /users/{id}", s.auth(s.userPage))
	m.HandleFunc("POST /users/{id}", s.auth(s.updateUser))

	m.HandleFunc("GET /p/{p}", s.auth(s.project(s.dashboard)))
	m.HandleFunc("GET /p/{p}/strings", s.auth(s.project(s.stringsPage)))
	m.HandleFunc("POST /p/{p}/keys", s.auth(s.project(s.createKey)))
	m.HandleFunc("GET /p/{p}/keys/{id}", s.auth(s.project(s.keyPage)))
	m.HandleFunc("POST /p/{p}/keys/{id}/translate", s.auth(s.project(s.translate)))
	m.HandleFunc("POST /p/{p}/keys/{id}/constraints", s.auth(s.project(s.setConstraints)))
	m.HandleFunc("POST /p/{p}/keys/{id}/source", s.auth(s.project(s.updateSource)))
	m.HandleFunc("POST /p/{p}/keys/{id}/archive", s.auth(s.project(s.archive)))
	m.HandleFunc("POST /p/{p}/versions/{vid}/review", s.auth(s.project(s.review)))
	m.HandleFunc("POST /p/{p}/approve-pending", s.auth(s.project(s.approvePending)))
	m.HandleFunc("GET /p/{p}/releases", s.auth(s.project(s.releases)))
	m.HandleFunc("POST /p/{p}/releases", s.auth(s.project(s.publish)))
	m.HandleFunc("GET /p/{p}/releases/{r}", s.auth(s.project(s.releasePage)))
	m.HandleFunc("POST /p/{p}/releases/{r}/republish", s.auth(s.project(s.republish)))
	m.HandleFunc("GET /p/{p}/releases/{r}/files/{name}", s.auth(s.project(s.downloadARB)))
	m.HandleFunc("GET /p/{p}/releases/{r}/l10n.zip", s.auth(s.project(s.downloadZip)))
	m.HandleFunc("GET /p/{p}/import", s.auth(s.project(s.importPage)))
	m.HandleFunc("POST /p/{p}/import", s.auth(s.project(s.importFile)))
	m.HandleFunc("GET /p/{p}/settings", s.auth(s.project(s.settings)))
	m.HandleFunc("POST /p/{p}/locales", s.auth(s.project(s.setLocale)))
	m.HandleFunc("GET /p/{p}/activity", s.auth(s.project(s.activity)))
	s.mux = m
}

// projectHandler is a handler inside a project.
type projectHandler func(w http.ResponseWriter, r *http.Request, u tms.User, p tms.Project) error

func (s *Server) project(h projectHandler) handler {
	return func(w http.ResponseWriter, r *http.Request, u tms.User) error {
		p, err := s.svc.Project(r.Context(), r.PathValue("p"))
		if err != nil {
			return err
		}
		return h(w, r, u, p)
	}
}

func redirect(w http.ResponseWriter, r *http.Request, to string) error {
	http.Redirect(w, r, to, http.StatusSeeOther)
	return nil
}

func pathID(r *http.Request, name string) (int64, error) {
	id, err := strconv.ParseInt(r.PathValue(name), 10, 64)
	if err != nil {
		return 0, service.ErrNotFound
	}
	return id, nil
}

func (s *Server) loginPage(w http.ResponseWriter, r *http.Request) {
	s.render(w, r, "login", page{Title: "Đăng nhập", Data: map[string]string{"Next": safeNext(r.URL.Query().Get("next"))}})
}

func safeNext(next string) string {
	if strings.HasPrefix(next, "/") && !strings.HasPrefix(next, "//") && !strings.HasPrefix(next, "/\\") {
		return next
	}
	return "/"
}

func (s *Server) login(w http.ResponseWriter, r *http.Request) {
	if err := r.ParseForm(); err != nil {
		http.Error(w, "Yêu cầu không hợp lệ.", http.StatusBadRequest)
		return
	}
	next := safeNext(r.PostFormValue("next"))
	token, _, _, err := s.svc.Login(r.Context(), r.PostFormValue("email"), r.PostFormValue("password"))
	if err != nil {
		var se *service.Error
		if !errors.As(err, &se) {
			s.fail(w, r, err)
			return
		}
		s.flash(w, "error", err.Error())
		http.Redirect(w, r, "/login?next="+url.QueryEscape(next), http.StatusSeeOther)
		return
	}
	s.setCookie(w, sessionCookie, token, sessionTTL)
	http.Redirect(w, r, next, http.StatusSeeOther)
}

func (s *Server) logout(w http.ResponseWriter, r *http.Request, u tms.User) error {
	if c, err := r.Cookie(sessionCookie); err == nil {
		if err := s.svc.Logout(r.Context(), c.Value); err != nil {
			return err
		}
	}
	s.clearCookie(w, sessionCookie)
	return redirect(w, r, "/login")
}

func (s *Server) home(w http.ResponseWriter, r *http.Request, u tms.User) error {
	projects, err := s.svc.Projects(r.Context())
	if err != nil {
		return err
	}
	if len(projects) == 1 {
		return redirect(w, r, "/p/"+projects[0].Slug)
	}
	return s.render(w, r, "home", page{Title: "Dự án", Data: projects})
}

func (s *Server) account(w http.ResponseWriter, r *http.Request, u tms.User) error {
	return s.render(w, r, "account", page{Title: "Tài khoản", Section: "account"})
}

func (s *Server) changePassword(w http.ResponseWriter, r *http.Request, u tms.User) error {
	if r.PostFormValue("next") != r.PostFormValue("confirm") {
		s.flash(w, "error", "Hai mật khẩu mới không giống nhau.")
		return redirect(w, r, "/account")
	}
	if err := s.svc.ChangeOwnPassword(r.Context(), u, r.PostFormValue("current"), r.PostFormValue("next")); err != nil {
		return err
	}
	s.clearCookie(w, sessionCookie)
	s.flash(w, "ok", "Đã đổi mật khẩu. Hãy đăng nhập lại.")
	return redirect(w, r, "/login")
}

type usersData struct {
	Users   []tms.User
	Locales []string
	Edit    *tms.User
}

func (s *Server) allLocaleCodes(r *http.Request) []string {
	seen := map[string]bool{}
	projects, _ := s.svc.Projects(r.Context())
	for _, p := range projects {
		ls, _ := s.svc.TargetLocales(r.Context(), p)
		for _, l := range ls {
			seen[l.Code] = true
		}
	}
	out := make([]string, 0, len(seen))
	for c := range seen {
		out = append(out, c)
	}
	sort.Strings(out)
	return out
}

func (s *Server) users(w http.ResponseWriter, r *http.Request, u tms.User) error {
	list, err := s.svc.Users(r.Context(), u)
	if err != nil {
		return err
	}
	return s.render(w, r, "users", page{Title: "Người dùng", Section: "users", Data: usersData{Users: list, Locales: s.allLocaleCodes(r)}})
}

func (s *Server) createUser(w http.ResponseWriter, r *http.Request, u tms.User) error {
	f := r.PostForm
	id, err := s.svc.CreateUser(r.Context(), u, f.Get("email"), f.Get("name"), f.Get("password"), tms.Role(f.Get("role")), f["locales"])
	if err != nil {
		return err
	}
	s.flash(w, "ok", "Đã tạo người dùng.")
	return redirect(w, r, fmt.Sprintf("/users/%d", id))
}

func (s *Server) userPage(w http.ResponseWriter, r *http.Request, u tms.User) error {
	id, err := pathID(r, "id")
	if err != nil {
		return err
	}
	target, err := s.svc.User(r.Context(), u, id)
	if err != nil {
		return err
	}
	return s.render(w, r, "user", page{Title: target.Name, Section: "users", Data: usersData{Edit: &target, Locales: s.allLocaleCodes(r)}})
}

func (s *Server) updateUser(w http.ResponseWriter, r *http.Request, u tms.User) error {
	id, err := pathID(r, "id")
	if err != nil {
		return err
	}
	f := r.PostForm
	if err := s.svc.UpdateUser(r.Context(), u, id, f.Get("name"), tms.Role(f.Get("role")), f.Get("active") == "on", f["locales"], f.Get("password")); err != nil {
		return err
	}
	s.flash(w, "ok", "Đã lưu.")
	return redirect(w, r, fmt.Sprintf("/users/%d", id))
}

type dashboardData struct {
	Stats    []service.Stats
	Keys     int
	Releases []tms.Release
	Activity []tms.AuditEntry
}

func (s *Server) dashboard(w http.ResponseWriter, r *http.Request, u tms.User, p tms.Project) error {
	ctx := r.Context()
	stats, err := s.svc.Stats(ctx, p)
	if err != nil {
		return err
	}
	rows, err := s.svc.Rows(ctx, p, p.SourceLocale)
	if err != nil {
		return err
	}
	rel, err := s.svc.Releases(ctx, p)
	if err != nil {
		return err
	}
	if len(rel) > 5 {
		rel = rel[:5]
	}
	act, err := s.svc.Activity(ctx, p, 12)
	if err != nil {
		return err
	}
	return s.render(w, r, "dashboard", page{Title: p.Name, Section: "dashboard", Project: &p,
		Data: dashboardData{Stats: stats, Keys: len(rows), Releases: rel, Activity: act}})
}

// pickLocale chooses the language a page works on: the one asked for, else the first the user may translate.
func (s *Server) pickLocale(r *http.Request, u tms.User, p tms.Project) (string, []tms.Locale, error) {
	targets, err := s.svc.TargetLocales(r.Context(), p)
	if err != nil {
		return "", nil, err
	}
	want := r.URL.Query().Get("locale")
	if want == "" {
		want = r.PostFormValue("locale")
	}
	for _, l := range targets {
		if l.Code == want {
			return want, targets, nil
		}
	}
	for _, l := range targets {
		if u.CanTranslate(l.Code) {
			return l.Code, targets, nil
		}
	}
	if len(targets) > 0 {
		return targets[0].Code, targets, nil
	}
	return "", targets, service.ErrNotFound
}

type stringsData struct {
	Locale  string
	Targets []tms.Locale
	Filter  string
	Query   string
	Rows    []service.Row
	Total   int
	CanEdit bool
	Filters [][2]string
}

var filters = [][2]string{{"all", "Tất cả"}, {"todo", "Cần xử lý"}, {"missing", "Chưa dịch"}, {"pending", "Chờ duyệt"},
	{"rejected", "Bị trả lại"}, {"outdated", "Nguồn đã đổi"}, {"approved", "Đã duyệt"}, {"violations", "Vi phạm ràng buộc"}}

func (s *Server) stringsPage(w http.ResponseWriter, r *http.Request, u tms.User, p tms.Project) error {
	locale, targets, err := s.pickLocale(r, u, p)
	if err != nil {
		return err
	}
	rows, err := s.svc.Rows(r.Context(), p, locale)
	if err != nil {
		return err
	}
	q := r.URL.Query()
	filter := q.Get("filter")
	if filter == "" {
		filter = "all"
	}
	shown := service.Filter(rows, filter, q.Get("q"))
	return s.render(w, r, "strings", page{Title: "Chuỗi · " + locale, Section: "strings", Project: &p,
		Data: stringsData{Locale: locale, Targets: targets, Filter: filter, Query: q.Get("q"), Rows: shown, Total: len(rows),
			CanEdit: u.CanTranslate(locale), Filters: filters}})
}

type keyData struct {
	service.Detail
	Targets []tms.Locale
	CanEdit bool
	Draft   string
	Errors  []tms.Violation
	Back    string
	Next    int64
}

func (s *Server) keyPage(w http.ResponseWriter, r *http.Request, u tms.User, p tms.Project) error {
	return s.renderKey(w, r, u, p, nil, nil)
}

// renderKey shows the editor, with the text a user typed when it was refused.
func (s *Server) renderKey(w http.ResponseWriter, r *http.Request, u tms.User, p tms.Project, draft *string, errs []tms.Violation) error {
	id, err := pathID(r, "id")
	if err != nil {
		return err
	}
	locale, targets, err := s.pickLocale(r, u, p)
	if err != nil {
		return err
	}
	d, err := s.svc.Detail(r.Context(), p, id, locale)
	if err != nil {
		return err
	}
	kd := keyData{Detail: d, Targets: targets, CanEdit: u.CanTranslate(locale) && !d.Key.Archived, Errors: errs}
	switch {
	case draft != nil:
		kd.Draft = *draft
	case len(d.History) > 0:
		kd.Draft = d.History[0].Text
	}
	kd.Back = r.URL.Query().Get("back")
	if kd.Back == "" {
		kd.Back = r.PostFormValue("back")
	}
	kd.Back = safeNext(kd.Back)
	if kd.Back == "/" {
		kd.Back = fmt.Sprintf("/p/%s/strings?locale=%s", p.Slug, locale)
	}
	kd.Next = s.nextTodo(r, p, locale, id)
	if draft != nil {
		w.WriteHeader(http.StatusUnprocessableEntity)
	}
	return s.render(w, r, "key", page{Title: d.Key.Key, Section: "strings", Project: &p, Data: kd})
}

// nextTodo finds the next key after id that still needs work in locale, for "save and next".
func (s *Server) nextTodo(r *http.Request, p tms.Project, locale string, id int64) int64 {
	rows, err := s.svc.Rows(r.Context(), p, locale)
	if err != nil {
		return 0
	}
	todo := service.Filter(rows, "todo", "")
	for i, row := range todo {
		if row.Key.ID == id {
			if i+1 < len(todo) {
				return todo[i+1].Key.ID
			}
			break
		}
	}
	for _, row := range todo {
		if row.Key.ID != id {
			return row.Key.ID
		}
	}
	return 0
}

func (s *Server) translate(w http.ResponseWriter, r *http.Request, u tms.User, p tms.Project) error {
	id, err := pathID(r, "id")
	if err != nil {
		return err
	}
	locale := r.PostFormValue("locale")
	text := r.PostFormValue("text")
	v, created, err := s.svc.SaveTranslation(r.Context(), u, p, id, locale, text)
	var ve *service.ValidationError
	if errors.As(err, &ve) {
		q := r.URL.Query()
		q.Set("locale", locale)
		r.URL.RawQuery = q.Encode()
		return s.renderKey(w, r, u, p, &text, ve.Violations)
	}
	if err != nil {
		return err
	}
	if created {
		state := "đã duyệt"
		if v.Status == tms.StatusPending {
			state = "chờ duyệt"
		}
		s.flash(w, "ok", fmt.Sprintf("Đã lưu phiên bản v%d (%s).", v.Version, state))
	} else {
		s.flash(w, "info", "Nội dung không đổi, không tạo phiên bản mới.")
	}
	target := id
	if next, _ := strconv.ParseInt(r.PostFormValue("next"), 10, 64); next > 0 && r.PostFormValue("go") == "next" {
		target = next
	}
	return redirect(w, r, fmt.Sprintf("/p/%s/keys/%d?locale=%s&back=%s", p.Slug, target, url.QueryEscape(locale), url.QueryEscape(r.PostFormValue("back"))))
}

func optInt(v string) (*int, error) {
	v = strings.TrimSpace(v)
	if v == "" {
		return nil, nil
	}
	n, err := strconv.Atoi(v)
	if err != nil {
		return nil, &service.Error{Message: fmt.Sprintf("%q không phải số nguyên.", v)}
	}
	return &n, nil
}

func (s *Server) setConstraints(w http.ResponseWriter, r *http.Request, u tms.User, p tms.Project) error {
	id, err := pathID(r, "id")
	if err != nil {
		return err
	}
	f := r.PostForm
	var c tms.Constraints
	if c.MinLength, err = optInt(f.Get("minLength")); err != nil {
		return err
	}
	if c.MaxLength, err = optInt(f.Get("maxLength")); err != nil {
		return err
	}
	if c.MaxLines, err = optInt(f.Get("maxLines")); err != nil {
		return err
	}
	if pat := strings.TrimSpace(f.Get("pattern")); pat != "" {
		c.Pattern = &pat
	}
	if err := s.svc.SetConstraints(r.Context(), u, p, id, f.Get("scope"), c); err != nil {
		return err
	}
	s.flash(w, "ok", "Đã lưu ràng buộc.")
	return redirect(w, r, back(r))
}

func (s *Server) updateSource(w http.ResponseWriter, r *http.Request, u tms.User, p tms.Project) error {
	id, err := pathID(r, "id")
	if err != nil {
		return err
	}
	if err := s.svc.UpdateSource(r.Context(), u, p, id, r.PostFormValue("text"), r.PostFormValue("description")); err != nil {
		return err
	}
	s.flash(w, "ok", "Đã lưu bản gốc.")
	return redirect(w, r, back(r))
}

func (s *Server) archive(w http.ResponseWriter, r *http.Request, u tms.User, p tms.Project) error {
	id, err := pathID(r, "id")
	if err != nil {
		return err
	}
	archived := r.PostFormValue("archived") == "1"
	if err := s.svc.SetArchived(r.Context(), u, p, id, archived); err != nil {
		return err
	}
	if archived {
		s.flash(w, "ok", "Đã ngừng sử dụng chuỗi này.")
	} else {
		s.flash(w, "ok", "Đã dùng lại chuỗi này.")
	}
	return redirect(w, r, back(r))
}

func (s *Server) createKey(w http.ResponseWriter, r *http.Request, u tms.User, p tms.Project) error {
	id, err := s.svc.CreateKey(r.Context(), u, p, r.PostFormValue("key"), r.PostFormValue("text"), r.PostFormValue("description"))
	if err != nil {
		return err
	}
	s.flash(w, "ok", "Đã thêm chuỗi.")
	return redirect(w, r, fmt.Sprintf("/p/%s/keys/%d", p.Slug, id))
}

func (s *Server) review(w http.ResponseWriter, r *http.Request, u tms.User, p tms.Project) error {
	vid, err := pathID(r, "vid")
	if err != nil {
		return err
	}
	approve := r.PostFormValue("decision") == "approve"
	if err := s.svc.Review(r.Context(), u, p, vid, approve, r.PostFormValue("note")); err != nil {
		return err
	}
	if approve {
		s.flash(w, "ok", "Đã duyệt.")
	} else {
		s.flash(w, "ok", "Đã trả lại cho phiên dịch viên.")
	}
	return redirect(w, r, back(r))
}

type releasesData struct {
	Releases []tms.Release
	Plan     service.Plan
}

func (s *Server) releases(w http.ResponseWriter, r *http.Request, u tms.User, p tms.Project) error {
	list, err := s.svc.Releases(r.Context(), p)
	if err != nil {
		return err
	}
	plan, err := s.svc.Preview(r.Context(), p)
	if err != nil {
		return err
	}
	return s.render(w, r, "releases", page{Title: "Phát hành", Section: "releases", Project: &p, Data: releasesData{list, plan}})
}

// approvePending approves everything that waits for review in one language.
func (s *Server) approvePending(w http.ResponseWriter, r *http.Request, u tms.User, p tms.Project) error {
	approved, left, err := s.svc.ApprovePending(r.Context(), &u, p, r.PostFormValue("locale"))
	if err != nil {
		return err
	}
	msg := fmt.Sprintf("Đã duyệt %d bản dịch.", approved)
	if left > 0 {
		msg += fmt.Sprintf(" %d bản vi phạm ràng buộc được giữ lại ở trạng thái chờ duyệt.", left)
	}
	s.flash(w, "ok", msg)
	return redirect(w, r, back(r))
}

func (s *Server) publish(w http.ResponseWriter, r *http.Request, u tms.User, p tms.Project) error {
	rel, err := s.svc.Publish(r.Context(), &u, p, r.PostFormValue("notes"))
	if err != nil {
		return err
	}
	s.flash(w, "ok", fmt.Sprintf("Đã phát hành bản #%d. App sẽ tự tải ở lần kiểm tra kế tiếp.", rel.Number))
	return redirect(w, r, releaseURL(p, rel))
}

func (s *Server) republish(w http.ResponseWriter, r *http.Request, u tms.User, p tms.Project) error {
	old, err := s.release(r, p)
	if err != nil {
		return err
	}
	rel, err := s.svc.Republish(r.Context(), &u, p, old.Number)
	if err != nil {
		return err
	}
	s.flash(w, "ok", fmt.Sprintf("Đã phát hành lại nội dung bản #%d thành bản #%d.", old.Number, rel.Number))
	return redirect(w, r, releaseURL(p, rel))
}

func releaseURL(p tms.Project, rel tms.Release) string {
	return fmt.Sprintf("/p/%s/releases/%d", p.Slug, rel.Number)
}

// release is the release named in the path.
func (s *Server) release(r *http.Request, p tms.Project) (tms.Release, error) {
	number, err := strconv.Atoi(r.PathValue("r"))
	if err != nil {
		return tms.Release{}, service.ErrNotFound
	}
	return s.svc.Release(r.Context(), p, number)
}

type releaseData struct {
	Release  tms.Release
	Latest   bool
	Contents []shippedRow
	Locales  []tms.Locale
	Files    []string
}

type shippedRow struct {
	Key    string
	Source string
	Texts  []string // per target locale, "" when the source text is shown
}

func (s *Server) releasePage(w http.ResponseWriter, r *http.Request, u tms.User, p tms.Project) error {
	ctx := r.Context()
	rel, err := s.release(r, p)
	if err != nil {
		return err
	}
	latest, err := s.svc.LatestRelease(ctx, p)
	if err != nil {
		return err
	}
	targets, err := s.svc.TargetLocales(ctx, p)
	if err != nil {
		return err
	}
	d := releaseData{Release: rel, Latest: rel.Number == latest.Number, Locales: targets}
	contents, err := s.svc.ReleaseContents(ctx, rel)
	if err != nil {
		return err
	}
	for _, c := range contents {
		row := shippedRow{Key: c.Key, Source: c.Source}
		for _, l := range targets {
			row.Texts = append(row.Texts, c.Texts[l.Code])
		}
		d.Contents = append(d.Contents, row)
	}
	files, err := s.svc.ExportFiles(ctx, p, rel)
	if err != nil {
		return err
	}
	for _, f := range files {
		d.Files = append(d.Files, f.Name)
	}
	return s.render(w, r, "release", page{Title: fmt.Sprintf("Bản #%d", rel.Number), Section: "releases", Project: &p, Data: d})
}

func (s *Server) downloadARB(w http.ResponseWriter, r *http.Request, u tms.User, p tms.Project) error {
	rel, err := s.release(r, p)
	if err != nil {
		return err
	}
	files, err := s.svc.ExportFiles(r.Context(), p, rel)
	if err != nil {
		return err
	}
	for _, f := range files {
		if f.Name == r.PathValue("name") {
			w.Header().Set("Content-Type", "application/json; charset=utf-8")
			w.Header().Set("Content-Disposition", `attachment; filename="`+f.Name+`"`)
			_, err := w.Write(f.Data)
			return err
		}
	}
	return service.ErrNotFound
}

func (s *Server) downloadZip(w http.ResponseWriter, r *http.Request, u tms.User, p tms.Project) error {
	rel, err := s.release(r, p)
	if err != nil {
		return err
	}
	data, err := s.svc.ExportZip(r.Context(), p, rel)
	if err != nil {
		return err
	}
	name := fmt.Sprintf("%s-l10n-%d.zip", p.Slug, rel.Number)
	w.Header().Set("Content-Type", "application/zip")
	w.Header().Set("Content-Disposition", `attachment; filename="`+name+`"`)
	_, err = w.Write(data)
	return err
}

type importData struct {
	Targets []tms.Locale
	Result  *service.ImportResult
}

func (s *Server) importPage(w http.ResponseWriter, r *http.Request, u tms.User, p tms.Project) error {
	targets, err := s.svc.TargetLocales(r.Context(), p)
	if err != nil {
		return err
	}
	return s.render(w, r, "import", page{Title: "Nhập ARB", Section: "import", Project: &p, Data: importData{Targets: targets}})
}

func (s *Server) importFile(w http.ResponseWriter, r *http.Request, u tms.User, p tms.Project) error {
	file, _, err := r.FormFile("file")
	if err != nil {
		return &service.Error{Message: "Hãy chọn một tệp .arb."}
	}
	defer file.Close()
	data, err := io.ReadAll(io.LimitReader(file, 8<<20))
	if err != nil {
		return err
	}
	fileLocale, entries, err := tms.ParseARB(data)
	if err != nil {
		return &service.Error{Message: "Tệp ARB không đọc được: " + err.Error()}
	}
	locale := r.PostFormValue("locale")
	if locale == "auto" {
		locale = fileLocale
	}
	var res service.ImportResult
	if locale == p.SourceLocale {
		res, err = s.svc.ImportSource(r.Context(), &u, p, entries, r.PostFormValue("archiveMissing") == "on")
	} else {
		res, err = s.svc.ImportTranslations(r.Context(), &u, p, locale, entries, r.PostFormValue("approve") == "on")
	}
	if err != nil {
		return err
	}
	targets, err := s.svc.TargetLocales(r.Context(), p)
	if err != nil {
		return err
	}
	return s.render(w, r, "import", page{Title: "Nhập ARB", Section: "import", Project: &p, Data: importData{Targets: targets, Result: &res}})
}

func (s *Server) settings(w http.ResponseWriter, r *http.Request, u tms.User, p tms.Project) error {
	return s.render(w, r, "settings", page{Title: "Cài đặt", Section: "settings", Project: &p})
}

func (s *Server) setLocale(w http.ResponseWriter, r *http.Request, u tms.User, p tms.Project) error {
	if err := s.svc.SetLocale(r.Context(), u, p, r.PostFormValue("code"), r.PostFormValue("name"), r.PostFormValue("enabled") == "on"); err != nil {
		return err
	}
	if r.PostFormValue("code") != p.SourceLocale {
		if err := s.svc.SetDownloadable(r.Context(), &u, p, r.PostFormValue("code"), r.PostFormValue("downloadable") == "on"); err != nil {
			return err
		}
	}
	s.flash(w, "ok", "Đã lưu ngôn ngữ.")
	return redirect(w, r, "/p/"+p.Slug+"/settings")
}

func (s *Server) activity(w http.ResponseWriter, r *http.Request, u tms.User, p tms.Project) error {
	list, err := s.svc.Activity(r.Context(), p, 300)
	if err != nil {
		return err
	}
	return s.render(w, r, "activity", page{Title: "Nhật ký", Section: "activity", Project: &p, Data: list})
}
