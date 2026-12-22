package service

import (
	"context"
	"errors"
	"fmt"

	"github.com/jackc/pgx/v5"

	"github.com/daypick/tms/internal/tms"
)

// ImportResult says what an ARB import changed.
type ImportResult struct {
	Locale    string
	Source    bool
	Created   int // new keys
	Updated   int // keys whose source or description changed
	Saved     int // new translation versions
	Unchanged int
	Archived  int
	Skipped   int
	Problems  []string
}

func (r *ImportResult) skip(format string, args ...any) {
	r.Skipped++
	if len(r.Problems) < 200 {
		r.Problems = append(r.Problems, fmt.Sprintf(format, args...))
	}
}

type importedKey struct {
	id       int64
	archived bool
}

func (s *Service) keyIndex(ctx context.Context, tx pgx.Tx, p tms.Project) (map[string]importedKey, error) {
	rows, err := tx.Query(ctx, "SELECT id, key, archived_at IS NOT NULL FROM string_keys WHERE project_id = $1", p.ID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := map[string]importedKey{}
	for rows.Next() {
		var k importedKey
		var name string
		if err := rows.Scan(&k.id, &name, &k.archived); err != nil {
			return nil, err
		}
		out[name] = k
	}
	return out, rows.Err()
}

// ImportSource reads the source (template) ARB: new keys are added, changed texts become the next
// source version, the file's order becomes the key order and "x-constraints" become the keys'
// shared constraints. With archiveMissing, keys not in the file stop being used. u is nil for the
// command line.
func (s *Service) ImportSource(ctx context.Context, u *tms.User, p tms.Project, entries []tms.ArbEntry, archiveMissing bool) (ImportResult, error) {
	if u != nil {
		if err := requireOperator(*u); err != nil {
			return ImportResult{}, err
		}
	}
	res := ImportResult{Locale: p.SourceLocale, Source: true}
	err := s.tx(ctx, func(tx pgx.Tx) error {
		res = ImportResult{Locale: p.SourceLocale, Source: true}
		index, err := s.keyIndex(ctx, tx, p)
		if err != nil {
			return err
		}
		inFile := map[string]bool{}
		for i, e := range entries {
			text := normalize(e.Text)
			if !keyRE.MatchString(e.Key) {
				res.skip("%s: khoá không hợp lệ.", e.Key)
				continue
			}
			inFile[e.Key] = true
			existing, ok := index[e.Key]
			var id int64
			if !ok {
				if id, err = s.createKeyTx(ctx, tx, u, p, e.Key, text, e.Description); err != nil {
					var se *Error
					if errors.As(err, &se) {
						res.skip("%s: %s", e.Key, se.Message)
						continue
					}
					return err
				}
				res.Created++
			} else {
				id = existing.id
				if existing.archived {
					if err := s.setArchivedTx(ctx, tx, u, p, id, false); err != nil {
						return err
					}
				}
				k, err := s.key(ctx, tx, p, id, true)
				if err != nil {
					return err
				}
				if text == "" {
					res.skip("%s: bản gốc trống.", e.Key)
					continue
				}
				changed, err := s.setSourceTx(ctx, tx, u, p, k, text, e.Description)
				if err != nil {
					return err
				}
				if changed || existing.archived {
					res.Updated++
				} else {
					res.Unchanged++
				}
			}
			if _, err := tx.Exec(ctx, "UPDATE string_keys SET position = $2 WHERE id = $1", id, i+1); err != nil {
				return err
			}
			if !e.Constraints.Empty() {
				if err := s.setConstraintsTx(ctx, tx, u, p, id, "", e.Constraints); err != nil {
					return err
				}
			}
		}
		if archiveMissing {
			for name, k := range index {
				if !inFile[name] && !k.archived {
					if err := s.setArchivedTx(ctx, tx, u, p, k.id, true); err != nil {
						return err
					}
					res.Archived++
				}
			}
		}
		return audit(ctx, tx, p.ID, u, "import.source", fmt.Sprintf("Nhập bản gốc %s: %d mới, %d đổi, %d giữ nguyên, %d ngừng dùng, %d bỏ qua",
			p.SourceLocale, res.Created, res.Updated, res.Unchanged, res.Archived, res.Skipped))
	})
	return res, err
}

// ImportTranslations reads a translation ARB into locale. Each text that differs from the latest
// version becomes the next version, pending unless approve is set by an operator. A text recorded
// with "x-source" is linked to the source version it was made from, so a translation of older
// English shows as outdated. Texts that break the constraints or placeholders are skipped.
func (s *Service) ImportTranslations(ctx context.Context, u *tms.User, p tms.Project, locale string, entries []tms.ArbEntry, approve bool) (ImportResult, error) {
	if ok, err := s.isTarget(ctx, p, locale); err != nil {
		return ImportResult{}, err
	} else if !ok {
		return ImportResult{}, fail("Ngôn ngữ %q không phải ngôn ngữ dịch đang bật của dự án.", locale)
	}
	operator := u == nil || u.Role.CanOperate()
	if u != nil && !u.CanTranslate(locale) {
		return ImportResult{}, ErrForbidden
	}
	approve = approve && operator
	var res ImportResult
	err := s.tx(ctx, func(tx pgx.Tx) error {
		res = ImportResult{Locale: locale}
		index, err := s.keyIndex(ctx, tx, p)
		if err != nil {
			return err
		}
		for _, e := range entries {
			text := normalize(e.Text)
			k, ok := index[e.Key]
			if !ok || k.archived {
				res.skip("%s: khoá không có trong dự án.", e.Key)
				continue
			}
			if operator && !e.Constraints.Empty() {
				if err := s.setConstraintsTx(ctx, tx, u, p, k.id, locale, e.Constraints); err != nil {
					return err
				}
			}
			if text == "" {
				res.Unchanged++
				continue
			}
			sourceVersion := 0
			if e.Source != "" {
				err := tx.QueryRow(ctx, "SELECT version FROM source_versions WHERE key_id = $1 AND text = $2 ORDER BY version DESC LIMIT 1",
					k.id, normalize(e.Source)).Scan(&sourceVersion)
				if err != nil && !errors.Is(err, pgx.ErrNoRows) {
					return err
				}
			}
			_, created, err := s.saveTranslationTx(ctx, tx, u, p, k.id, locale, text, sourceVersion, approve, true)
			var ve *ValidationError
			switch {
			case errors.As(err, &ve):
				res.skip("%s: %s", e.Key, ve.Error())
			case err != nil:
				return err
			case created:
				res.Saved++
			default:
				res.Unchanged++
			}
		}
		state := "chờ duyệt"
		if approve {
			state = "đã duyệt"
		}
		return audit(ctx, tx, p.ID, u, "import.translations", fmt.Sprintf("Nhập bản dịch %s (%s): %d phiên bản mới, %d giữ nguyên, %d bỏ qua",
			locale, state, res.Saved, res.Unchanged, res.Skipped))
	})
	return res, err
}
