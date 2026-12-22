// Package sources keeps the connections that administrators set up in the app, links people to
// their accounts there, and runs one connector per connection.
package sources

import (
	"context"
	"encoding/json"
	"errors"
	"log"
	"net/url"
	"slices"
	"strings"
	"sync"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/daypick/notifigrammer/internal/connector"
	"github.com/daypick/notifigrammer/internal/connector/discord"
	"github.com/daypick/notifigrammer/internal/connector/zentao"
	"github.com/daypick/notifigrammer/internal/ingest"
	"github.com/daypick/notifigrammer/internal/runner"
	"github.com/daypick/notifigrammer/internal/secret"
)

// Types are the kinds of source, in the order the app shows them.
var Types = []string{zentao.Source, discord.Source}

// Problem is a mistake the person can fix. Code is stable; the app has its own text for it.
type Problem struct{ Code, Message string }

func (p *Problem) Error() string { return p.Message }

func problem(code, message string) error { return &Problem{code, message} }

// Choice is a product or channel to watch.
type Choice struct {
	ID   string `json:"id"`
	Name string `json:"name"`
}

// Settings is everything about a connection except its secret.
type Settings struct {
	URL         string   `json:"url,omitempty"`
	Account     string   `json:"account,omitempty"`
	Timezone    string   `json:"timezone,omitempty"`
	RequestType string   `json:"request_type,omitempty"`
	Watch       []Choice `json:"watch"`
}

func (s Settings) ids() []string {
	out := make([]string, len(s.Watch))
	for i, w := range s.Watch {
		out[i] = w.ID
	}
	return out
}

// Input is a connection as an administrator enters it. An empty secret keeps the stored one, as
// long as it would still go to the same place.
type Input struct {
	Settings
	Secret string `json:"secret"`
}

// Status is one source as one person sees it. Settings and Error are for administrators.
type Status struct {
	Type      string     `json:"type"`
	Connected bool       `json:"connected"`
	Failing   bool       `json:"failing"`
	SyncedAt  *time.Time `json:"synced_at"`
	Account   string     `json:"account"` // the person's own; empty when not linked
	Settings  *Settings  `json:"settings,omitempty"`
	Error     string     `json:"error,omitempty"`
}

type Manager struct {
	pool       *pgxpool.Pool
	box        *secret.Box
	run        *runner.Runner
	discordAPI string
	poke       chan struct{}

	mu     sync.Mutex
	broken map[string]string // connections that could not even start
}

// New makes a manager. discordAPI replaces Discord's address when not empty, for tests.
func New(pool *pgxpool.Pool, box *secret.Box, run *runner.Runner, discordAPI string) *Manager {
	return &Manager{pool: pool, box: box, run: run, discordAPI: discordAPI, poke: make(chan struct{}, 1), broken: map[string]string{}}
}

type stored struct {
	Settings
	secret   string
	revision int64
}

// load returns nil when the source is not connected. An unreadable secret comes back empty with
// secret.ErrUnreadable.
func (m *Manager) load(ctx context.Context, kind string) (*stored, error) {
	var s stored
	var sealed []byte
	err := m.pool.QueryRow(ctx, "SELECT settings, secret, revision FROM sources WHERE source_type = $1", kind).
		Scan(&s.Settings, &sealed, &s.revision)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, nil
	} else if err != nil {
		return nil, err
	}
	s.secret, err = m.box.Unseal(kind, sealed)
	return &s, err
}

func (m *Manager) zentao(s Settings, password string) (*zentao.Client, error) {
	// ZenTao's own default, unless its config/my.php says otherwise.
	zone := s.Timezone
	if zone == "" {
		zone = "Asia/Shanghai"
	}
	loc, err := time.LoadLocation(zone)
	if err != nil || zone == "Local" {
		return nil, problem("source_timezone", "múi giờ không hợp lệ")
	}
	return zentao.New(s.URL, s.Account, password, s.ids(), loc), nil
}

func (m *Manager) discord(token string, channels []string) *discord.Client {
	if m.discordAPI != "" {
		return discord.NewAt(m.discordAPI, token, channels)
	}
	return discord.New(token, channels)
}

func (m *Manager) connector(kind string, s *stored) (connector.Connector, error) {
	if kind == zentao.Source {
		return m.zentao(s.Settings, s.secret)
	}
	return m.discord(s.secret, s.ids()), nil
}

// place is what a secret and all stored data belong to; http and https of one host are the same.
func place(address string) string {
	u, err := url.Parse(address)
	if err != nil {
		return address
	}
	return strings.ToLower(u.Host) + strings.TrimRight(u.Path, "/")
}

// complete checks what was typed and fills in the stored secret.
func (m *Manager) complete(ctx context.Context, kind string, in *Input) (old *stored, err error) {
	if !slices.Contains(Types, kind) {
		return nil, problem("source_unknown", "không có loại nguồn này")
	}
	old, err = m.load(ctx, kind)
	if err != nil && !errors.Is(err, secret.ErrUnreadable) {
		return nil, err
	}
	in.RequestType = ""
	if kind == zentao.Source {
		u, err := url.Parse(strings.TrimSpace(in.URL))
		if err != nil || (u.Scheme != "http" && u.Scheme != "https") || u.Host == "" || u.User != nil {
			return nil, problem("source_address", "địa chỉ ZenTao phải bắt đầu bằng http:// hoặc https://")
		}
		in.URL = u.Scheme + "://" + u.Host + strings.TrimRight(u.Path, "/")
		if in.Account = strings.TrimSpace(in.Account); in.Account == "" {
			return nil, problem("source_sign_in", "cần tài khoản ZenTao")
		}
	} else {
		in.URL, in.Account, in.Timezone = "", "", ""
		in.Secret = strings.TrimSpace(in.Secret)
	}
	if in.Secret == "" {
		// The exact address, so a stored password never goes to another host or over plain HTTP.
		if old == nil || old.secret == "" || old.URL != in.URL || old.Account != in.Account {
			return nil, problem("source_secret", "cần nhập lại mật khẩu hoặc mã bot")
		}
		in.Secret = old.secret
	}
	return old, nil
}

// Options lists the products or channels that can be watched.
func (m *Manager) Options(ctx context.Context, kind string, in Input) ([]Choice, error) {
	if _, err := m.complete(ctx, kind, &in); err != nil {
		return nil, err
	}
	ctx, cancel := context.WithTimeout(ctx, zentao.SetupTimeout)
	defer cancel()
	out := []Choice{}
	if kind == zentao.Source {
		c, err := m.zentao(in.Settings, in.Secret)
		if err != nil {
			return nil, err
		}
		if _, err := c.Check(ctx); err != nil {
			return nil, explain(kind, err)
		}
		all, err := c.Products(ctx)
		if err != nil {
			return nil, explain(kind, err)
		}
		for _, p := range all {
			out = append(out, Choice{p.ID, p.Name})
		}
		return out, nil
	}
	all, err := m.discord(in.Secret, nil).Channels(ctx)
	if err != nil {
		return nil, explain(kind, err)
	}
	for _, c := range all {
		out = append(out, Choice{c.ID, c.Name})
	}
	return out, nil
}

// Save tests the connection, then stores it and restarts its connector.
func (m *Manager) Save(ctx context.Context, user int64, kind string, in Input) error {
	old, err := m.complete(ctx, kind, &in)
	if err != nil {
		return err
	}
	if len(in.Watch) == 0 || len(in.Watch) > 200 {
		return problem("source_watch", "chọn ít nhất một sản phẩm hoặc kênh")
	}
	for _, w := range in.Watch {
		if !digits(w.ID) || len([]rune(w.Name)) > 200 {
			return problem("source_watch", "lựa chọn không hợp lệ")
		}
	}
	check, cancel := context.WithTimeout(ctx, zentao.SetupTimeout)
	defer cancel()
	if kind == zentao.Source {
		c, err := m.zentao(in.Settings, in.Secret)
		if err != nil {
			return err
		}
		if in.RequestType, err = c.Check(check); err != nil {
			return explain(kind, err)
		}
	} else if err := m.discord(in.Secret, in.ids()).Check(check); err != nil {
		return explain(kind, err)
	}
	settings, err := json.Marshal(in.Settings)
	if err != nil {
		return err
	}
	return m.change(ctx, func(tx pgx.Tx) error {
		if old != nil && place(old.URL) != place(in.URL) {
			// Another ZenTao numbers its bugs and people differently.
			if err := forget(ctx, tx, kind); err != nil {
				return err
			}
		}
		if kind == discord.Source {
			// A channel that is added again starts from now.
			if _, err := tx.Exec(ctx, "DELETE FROM sync_cursors WHERE source_type = $1 AND scope <> ALL($2)", kind, in.ids()); err != nil {
				return err
			}
		}
		// Forget past failures, so the new settings are tried at once.
		if _, err := tx.Exec(ctx, `UPDATE sync_cursors SET failures = 0, last_status = 'ok', last_error = '', next_run_at = now()
			WHERE source_type = $1`, kind); err != nil {
			return err
		}
		_, err := tx.Exec(ctx, `INSERT INTO sources (source_type, settings, secret, updated_by) VALUES ($1, $2, $3, $4)
			ON CONFLICT (source_type) DO UPDATE SET settings = excluded.settings, secret = excluded.secret,
			updated_by = excluded.updated_by, updated_at = now(), revision = nextval('source_revisions')`,
			kind, settings, m.box.Seal(kind, in.Secret), user)
		return err
	})
}

// Delete disconnects a source and removes its secret, links and notifications.
func (m *Manager) Delete(ctx context.Context, kind string) error {
	return m.change(ctx, func(tx pgx.Tx) error {
		if _, err := tx.Exec(ctx, "DELETE FROM sources WHERE source_type = $1", kind); err != nil {
			return err
		}
		return forget(ctx, tx, kind)
	})
}

// change commits fn, refreshes open apps and tells Run.
func (m *Manager) change(ctx context.Context, fn func(pgx.Tx) error) error {
	err := pgx.BeginFunc(ctx, m.pool, func(tx pgx.Tx) error {
		if err := fn(tx); err != nil {
			return err
		}
		return ingest.Notify(ctx, tx, 0)
	})
	if err == nil {
		select {
		case m.poke <- struct{}{}:
		default:
		}
	}
	return err
}

func forget(ctx context.Context, tx pgx.Tx, kind string) error {
	for _, table := range []string{"sync_cursors", "source_identities", "notifications"} {
		if _, err := tx.Exec(ctx, "DELETE FROM "+table+" WHERE source_type = $1", kind); err != nil {
			return err
		}
	}
	return nil
}

// Link connects a person to their own account. ZenTao confirms it with their password, which is
// not kept. A Discord id is only checked to exist.
func (m *Manager) Link(ctx context.Context, user int64, kind, account, password string) (string, error) {
	s, err := m.load(ctx, kind)
	if err != nil {
		return "", err
	}
	if s == nil {
		return "", problem("source_missing", "nguồn này chưa được kết nối")
	}
	check, cancel := context.WithTimeout(ctx, zentao.SetupTimeout)
	defer cancel()
	account = strings.TrimSpace(account)
	var name string
	if kind == zentao.Source {
		if account == "" || password == "" {
			return "", problem("source_sign_in", "cần tài khoản và mật khẩu ZenTao")
		}
		own := s.Settings
		own.Account = account
		c, err := m.zentao(own, password)
		if err != nil {
			return "", err
		}
		if account, name, err = c.Me(check); err != nil {
			return "", explain(kind, err)
		}
	} else {
		if !digits(account) {
			return "", problem("source_user", "ID Discord chỉ gồm chữ số")
		}
		if name, err = m.discord(s.secret, nil).User(check, account); err != nil {
			return "", explain(kind, err)
		}
	}
	label := account
	if name != "" && name != account {
		label = name + " (" + account + ")"
	}
	err = pgx.BeginFunc(ctx, m.pool, func(tx pgx.Tx) error {
		if _, err := tx.Exec(ctx, "DELETE FROM source_identities WHERE source_type = $1 AND user_id = $2", kind, user); err != nil {
			return err
		}
		_, err := tx.Exec(ctx, "INSERT INTO source_identities (source_type, external_id, user_id, label) VALUES ($1, $2, $3, $4)", kind, account, user, label)
		return err
	})
	var pg *pgconn.PgError
	if errors.As(err, &pg) && pg.Code == "23505" {
		return "", problem("source_taken", "tài khoản này đã gắn với người khác")
	}
	return label, err
}

func (m *Manager) Unlink(ctx context.Context, user int64, kind string) error {
	_, err := m.pool.Exec(ctx, "DELETE FROM source_identities WHERE source_type = $1 AND user_id = $2", kind, user)
	return err
}

// List describes every kind of source for one person.
func (m *Manager) List(ctx context.Context, user int64, admin bool) ([]Status, error) {
	rows, err := m.pool.Query(ctx, `SELECT s.source_type, s.settings,
			COALESCE((SELECT bool_or(c.last_status = 'failed') FROM sync_cursors c WHERE c.source_type = s.source_type), false),
			COALESCE((SELECT c.last_error FROM sync_cursors c WHERE c.source_type = s.source_type AND c.last_status = 'failed' ORDER BY c.scope LIMIT 1), ''),
			(SELECT min(c.updated_at) FROM sync_cursors c WHERE c.source_type = s.source_type AND c.last_status = 'ok'),
			COALESCE((SELECT COALESCE(NULLIF(i.label, ''), i.external_id) FROM source_identities i
				WHERE i.source_type = s.source_type AND i.user_id = $1 LIMIT 1), '')
		FROM sources s`, user)
	if err != nil {
		return nil, err
	}
	found := map[string]Status{}
	for rows.Next() {
		s := Status{Connected: true, Settings: &Settings{}}
		if err := rows.Scan(&s.Type, s.Settings, &s.Failing, &s.Error, &s.SyncedAt, &s.Account); err != nil {
			rows.Close()
			return nil, err
		}
		found[s.Type] = s
	}
	if err := rows.Err(); err != nil {
		return nil, err
	}
	m.mu.Lock()
	defer m.mu.Unlock()
	out := make([]Status, 0, len(Types))
	for _, kind := range Types {
		s, ok := found[kind]
		if !ok {
			s = Status{Type: kind}
		} else if why := m.broken[kind]; why != "" {
			s.Failing, s.Error = true, why
		}
		if !admin {
			s.Settings, s.Error = nil, ""
		}
		out = append(out, s)
	}
	return out, nil
}

// Links returns a function giving the address of the original of a notification, or "".
func (m *Manager) Links(ctx context.Context) (func(kind string, target json.RawMessage) string, error) {
	var z Settings
	err := m.pool.QueryRow(ctx, "SELECT settings FROM sources WHERE source_type = $1", zentao.Source).Scan(&z)
	if err != nil && !errors.Is(err, pgx.ErrNoRows) {
		return nil, err
	}
	return func(kind string, target json.RawMessage) string {
		var t map[string]string
		if json.Unmarshal(target, &t) != nil || t["id"] == "" {
			return ""
		}
		switch {
		case kind == zentao.Source && z.URL != "" && t["kind"] == "bug":
			return zentao.BugURL(z.URL, z.RequestType, t["id"])
		case kind == discord.Source:
			return discord.MessageURL(t["guild"], t["channel"], t["id"])
		}
		return ""
	}, nil
}

// Run keeps one connector running per connection and restarts it when its settings change, here
// or on another server.
func (m *Manager) Run(ctx context.Context) {
	type job struct {
		revision int64
		stop     func()
	}
	jobs := map[string]job{}
	defer func() {
		for _, j := range jobs {
			j.stop()
		}
	}()
	for ctx.Err() == nil {
		for _, kind := range Types {
			s, err := m.load(ctx, kind)
			if err != nil && !errors.Is(err, secret.ErrUnreadable) {
				if ctx.Err() == nil {
					log.Printf("đọc cấu hình %s: %v", kind, err)
				}
				continue // keep what runs
			}
			var revision int64
			if s != nil {
				revision = s.revision
			}
			if jobs[kind].revision == revision {
				continue
			}
			if j, ok := jobs[kind]; ok {
				j.stop() // waits, so the old one cannot write after the new one starts
				delete(jobs, kind)
			}
			var c connector.Connector
			if s != nil && err == nil {
				c, err = m.connector(kind, s)
			}
			m.mu.Lock()
			delete(m.broken, kind)
			if err != nil {
				m.broken[kind] = err.Error()
			}
			m.mu.Unlock()
			if s == nil {
				log.Printf("nguồn %s: đã ngắt", kind)
				continue
			}
			if err != nil {
				log.Printf("nguồn %s: %v", kind, err)
				jobs[kind] = job{revision, func() {}}
				continue
			}
			log.Printf("nguồn %s: %d phạm vi", kind, len(c.Scopes()))
			own, cancel := context.WithCancel(ctx)
			done := make(chan struct{})
			go func() {
				defer close(done)
				m.run.Run(own, c)
			}()
			jobs[kind] = job{revision, func() { cancel(); <-done }}
		}
		select {
		case <-ctx.Done():
		case <-m.poke:
		case <-time.After(5 * time.Second):
		}
	}
}

// explain turns a connector's error into something the person can act on.
func explain(kind string, err error) error {
	switch {
	case errors.Is(err, zentao.ErrSignIn), errors.Is(err, discord.ErrToken):
		return problem("source_sign_in", err.Error())
	case errors.Is(err, zentao.ErrDenied), errors.Is(err, discord.ErrChannel):
		return problem("source_denied", err.Error())
	case errors.Is(err, discord.ErrUser):
		return problem("source_user", err.Error())
	}
	log.Printf("thử kết nối %s: %v", kind, err)
	return problem("source_unreachable", "không đọc được nguồn; kiểm tra địa chỉ và mạng")
}

func digits(s string) bool {
	return s != "" && len(s) <= 20 && strings.Trim(s, "0123456789") == ""
}
