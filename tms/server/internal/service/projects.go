package service

import (
	"context"
	"fmt"
	"regexp"
	"strings"

	"github.com/jackc/pgx/v5"

	"github.com/daypick/tms/internal/tms"
)

var (
	slugRE   = regexp.MustCompile(`^[a-z0-9][a-z0-9-]{0,39}$`)
	localeRE = regexp.MustCompile(`^[a-z]{2,3}(_[A-Za-z0-9]{2,8})*$`)
)

func (s *Service) Projects(ctx context.Context) ([]tms.Project, error) {
	rows, err := s.db.Query(ctx, "SELECT id, slug, name, source_locale FROM projects ORDER BY name")
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, func(r pgx.CollectableRow) (tms.Project, error) {
		var p tms.Project
		return p, r.Scan(&p.ID, &p.Slug, &p.Name, &p.SourceLocale)
	})
}

func (s *Service) Project(ctx context.Context, slug string) (tms.Project, error) {
	var p tms.Project
	err := s.db.QueryRow(ctx, "SELECT id, slug, name, source_locale FROM projects WHERE slug = $1", slug).
		Scan(&p.ID, &p.Slug, &p.Name, &p.SourceLocale)
	return p, notFound(err)
}

// EnsureProject returns the project with this slug, creating it with its source locale when missing.
func (s *Service) EnsureProject(ctx context.Context, slug, name, sourceLocale, sourceName string) (tms.Project, error) {
	if !slugRE.MatchString(slug) {
		return tms.Project{}, fail("Mã dự án %q không hợp lệ (chữ thường, số, dấu gạch).", slug)
	}
	if !localeRE.MatchString(sourceLocale) {
		return tms.Project{}, fail("Mã ngôn ngữ %q không hợp lệ.", sourceLocale)
	}
	err := s.tx(ctx, func(tx pgx.Tx) error {
		tag, err := tx.Exec(ctx, "INSERT INTO projects (slug, name, source_locale) VALUES ($1, $2, $3) ON CONFLICT (slug) DO NOTHING",
			slug, name, sourceLocale)
		if err != nil || tag.RowsAffected() == 0 {
			return err
		}
		var id int64
		if err := tx.QueryRow(ctx, "SELECT id FROM projects WHERE slug = $1", slug).Scan(&id); err != nil {
			return err
		}
		if _, err := tx.Exec(ctx, "INSERT INTO locales (project_id, code, name, enabled, position) VALUES ($1, $2, $3, TRUE, 0)",
			id, sourceLocale, sourceName); err != nil {
			return err
		}
		return audit(ctx, tx, id, nil, "project.create", fmt.Sprintf("Tạo dự án %s (nguồn %s)", slug, sourceLocale))
	})
	if err != nil {
		return tms.Project{}, err
	}
	return s.Project(ctx, slug)
}

// Locales lists every language of the project, the source first.
func (s *Service) Locales(ctx context.Context, p tms.Project) ([]tms.Locale, error) {
	rows, err := s.db.Query(ctx, `SELECT code, name, enabled, downloadable FROM locales WHERE project_id = $1
		ORDER BY code <> $2, position, code`, p.ID, p.SourceLocale)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, func(r pgx.CollectableRow) (tms.Locale, error) {
		var l tms.Locale
		return l, r.Scan(&l.Code, &l.Name, &l.Enabled, &l.Downloadable)
	})
}

// TargetLocales lists the enabled languages translations are made into.
func (s *Service) TargetLocales(ctx context.Context, p tms.Project) ([]tms.Locale, error) {
	all, err := s.Locales(ctx, p)
	if err != nil {
		return nil, err
	}
	var out []tms.Locale
	for _, l := range all {
		if l.Enabled && l.Code != p.SourceLocale {
			out = append(out, l)
		}
	}
	return out, nil
}

func (s *Service) isTarget(ctx context.Context, p tms.Project, locale string) (bool, error) {
	if locale == p.SourceLocale {
		return false, nil
	}
	var ok bool
	err := s.db.QueryRow(ctx, "SELECT EXISTS (SELECT 1 FROM locales WHERE project_id = $1 AND code = $2 AND enabled)", p.ID, locale).Scan(&ok)
	return ok, err
}

// SetLocale adds a language or changes its name and whether it is used.
func (s *Service) SetLocale(ctx context.Context, u tms.User, p tms.Project, code, name string, enabled bool) error {
	if err := requireOperator(u); err != nil {
		return err
	}
	return s.setLocale(ctx, &u, p, code, name, enabled)
}

// SetLocaleCLI adds or changes a language from the command line.
func (s *Service) SetLocaleCLI(ctx context.Context, p tms.Project, code, name string, enabled bool) error {
	return s.setLocale(ctx, nil, p, code, name, enabled)
}

func (s *Service) setLocale(ctx context.Context, u *tms.User, p tms.Project, code, name string, enabled bool) error {
	code = strings.TrimSpace(code)
	name = strings.TrimSpace(name)
	if !localeRE.MatchString(code) {
		return fail("Mã ngôn ngữ %q không hợp lệ. Dùng dạng vi, zh_Hans, pt_BR.", code)
	}
	if name == "" {
		name = code
	}
	if code == p.SourceLocale && !enabled {
		return fail("Không thể tắt ngôn ngữ nguồn.")
	}
	return s.tx(ctx, func(tx pgx.Tx) error {
		_, err := tx.Exec(ctx, `INSERT INTO locales (project_id, code, name, enabled, position)
			VALUES ($1, $2, $3, $4, (SELECT COALESCE(MAX(position), 0) + 1 FROM locales WHERE project_id = $1))
			ON CONFLICT (project_id, code) DO UPDATE SET name = EXCLUDED.name, enabled = EXCLUDED.enabled`,
			p.ID, code, name, enabled)
		if err != nil {
			return err
		}
		state := "bật"
		if !enabled {
			state = "tắt"
		}
		return audit(ctx, tx, p.ID, u, "locale.set", fmt.Sprintf("Ngôn ngữ %s (%s): %s", code, name, state))
	})
}

// SetDownloadable decides whether the app may download a language. It can only be turned on when
// every string has an approved translation; it stays on when new strings arrive later, and the app
// shows those in English until they are translated. u is nil for the command line.
func (s *Service) SetDownloadable(ctx context.Context, u *tms.User, p tms.Project, code string, on bool) error {
	if u != nil {
		if err := requireOperator(*u); err != nil {
			return err
		}
	}
	return s.tx(ctx, func(tx pgx.Tx) error {
		tag, err := tx.Exec(ctx, "UPDATE locales SET downloadable = $3 WHERE project_id = $1 AND code = $2 AND downloadable <> $3", p.ID, code, on)
		if err != nil || tag.RowsAffected() == 0 {
			return err
		}
		if on {
			var missing int
			if err := tx.QueryRow(ctx, `SELECT count(*) FROM string_keys k WHERE k.project_id = $1 AND k.archived_at IS NULL AND NOT EXISTS (
				SELECT 1 FROM translation_versions t WHERE t.key_id = k.id AND t.locale_code = $2 AND t.status = 'approved')`, p.ID, code).Scan(&missing); err != nil {
				return err
			}
			if missing > 0 {
				return fail("Chưa thể cho tải %s trong app: còn %d chuỗi chưa có bản dịch được duyệt.", code, missing)
			}
		}
		state := "cho phép"
		if !on {
			state = "ngừng cho"
		}
		return audit(ctx, tx, p.ID, u, "locale.download", fmt.Sprintf("Ngôn ngữ %s: %s tải trong app", code, state))
	})
}

// Activity lists the latest entries of the project's audit log.
func (s *Service) Activity(ctx context.Context, p tms.Project, limit int) ([]tms.AuditEntry, error) {
	rows, err := s.db.Query(ctx, `SELECT at, user_name, action, details FROM audit_log
		WHERE project_id = $1 ORDER BY at DESC, id DESC LIMIT $2`, p.ID, limit)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, func(r pgx.CollectableRow) (tms.AuditEntry, error) {
		var a tms.AuditEntry
		return a, r.Scan(&a.At, &a.User, &a.Action, &a.Details)
	})
}
