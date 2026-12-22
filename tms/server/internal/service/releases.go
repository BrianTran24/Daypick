package service

import (
	"archive/zip"
	"bytes"
	"context"
	"errors"
	"fmt"
	"maps"
	"regexp"
	"sort"
	"strings"

	"github.com/jackc/pgx/v5"

	"github.com/daypick/tms/internal/tms"
)

// Plan is what publishing now would ship.
type Plan struct {
	Keys     int
	Locales  []LocalePlan
	Problems []Problem // approved texts that break today's constraints; they block publishing
}

func (p Plan) Blocked() bool { return len(p.Problems) > 0 }

// LocalePlan counts what one locale would ship.
type LocalePlan struct {
	Locale   tms.Locale
	Approved int // approved translations of the current source
	Outdated int // approved translations of an older source (shipped, but the source changed since)
	Fallback int // no approved translation: the app shows the source text
	Percent  int
}

// Problem is an approved text that may not be published.
type Problem struct {
	KeyID    int64
	Key      string
	Locale   string
	Version  int
	Text     string
	Messages []string
}

// Shipped is one key of a release.
type Shipped struct {
	Key          string
	Description  string
	Source       string
	Placeholders []string
	Texts        map[string]string // per target locale; missing when the source text is shown
}

// File is one exported file.
type File struct {
	Name string
	Data []byte
}

var appVersionRE = regexp.MustCompile(`^[0-9A-Za-z][0-9A-Za-z.+_-]{0,39}$`)

const releaseQuery = `SELECT r.id, r.number, r.notes, r.published_by, r.published_at,
	ARRAY(SELECT b.app_version FROM app_builds b WHERE b.release_id = r.id ORDER BY b.created_at) FROM releases r `

func scanRelease(r pgx.Row) (tms.Release, error) {
	var rel tms.Release
	err := r.Scan(&rel.ID, &rel.Number, &rel.Notes, &rel.PublishedBy, &rel.PublishedAt, &rel.AppVersions)
	return rel, err
}

// Releases lists the project's releases, newest first.
func (s *Service) Releases(ctx context.Context, p tms.Project) ([]tms.Release, error) {
	rows, err := s.db.Query(ctx, releaseQuery+"WHERE r.project_id = $1 ORDER BY r.number DESC", p.ID)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, func(r pgx.CollectableRow) (tms.Release, error) { return scanRelease(r) })
}

func (s *Service) Release(ctx context.Context, p tms.Project, number int) (tms.Release, error) {
	rel, err := scanRelease(s.db.QueryRow(ctx, releaseQuery+"WHERE r.project_id = $1 AND r.number = $2", p.ID, number))
	return rel, notFound(err)
}

// LatestRelease returns ErrNotFound when nothing has been published.
func (s *Service) LatestRelease(ctx context.Context, p tms.Project) (tms.Release, error) {
	rel, err := scanRelease(s.db.QueryRow(ctx, releaseQuery+"WHERE r.project_id = $1 ORDER BY r.number DESC LIMIT 1", p.ID))
	return rel, notFound(err)
}

// planned is one key and locale of a plan.
type planned struct {
	keyID, sourceVersionID int64
	locale                 string
	translationID          *int64
}

// Preview computes what publishing now would ship.
func (s *Service) Preview(ctx context.Context, p tms.Project) (Plan, error) {
	plan, _, err := s.plan(ctx, s.db, p)
	return plan, err
}

func (s *Service) plan(ctx context.Context, q querier, p tms.Project) (Plan, []planned, error) {
	keys, err := s.keys(ctx, q, p)
	if err != nil {
		return Plan{}, nil, err
	}
	rows, err := q.Query(ctx, `SELECT k.id, sv.id FROM string_keys k
		JOIN source_versions sv ON sv.key_id = k.id AND sv.version = k.current_source_version
		WHERE k.project_id = $1 AND k.archived_at IS NULL`, p.ID)
	if err != nil {
		return Plan{}, nil, err
	}
	sourceIDs := map[int64]int64{}
	for rows.Next() {
		var k, sv int64
		if err := rows.Scan(&k, &sv); err != nil {
			rows.Close()
			return Plan{}, nil, err
		}
		sourceIDs[k] = sv
	}
	rows.Close()
	if err := rows.Err(); err != nil {
		return Plan{}, nil, err
	}
	cs, err := s.constraints(ctx, q, p, 0)
	if err != nil {
		return Plan{}, nil, err
	}
	all, err := s.Locales(ctx, p)
	if err != nil {
		return Plan{}, nil, err
	}
	plan := Plan{Keys: len(keys)}
	var items []planned
	for _, k := range keys {
		items = append(items, planned{keyID: k.ID, sourceVersionID: sourceIDs[k.ID], locale: p.SourceLocale})
	}
	for _, l := range all {
		if !l.Enabled || l.Code == p.SourceLocale {
			continue
		}
		approved, err := s.latest(ctx, q, p, l.Code, true)
		if err != nil {
			return Plan{}, nil, err
		}
		lp := LocalePlan{Locale: l}
		for _, k := range keys {
			item := planned{keyID: k.ID, sourceVersionID: sourceIDs[k.ID], locale: l.Code}
			v, ok := approved[k.ID]
			if !ok {
				lp.Fallback++
				items = append(items, item)
				continue
			}
			if vs := tms.Validate(v.Text, k.Placeholders, cs.effective(k.ID, l.Code)); len(vs) > 0 {
				msgs := make([]string, len(vs))
				for i, x := range vs {
					msgs[i] = x.Message
				}
				plan.Problems = append(plan.Problems, Problem{KeyID: k.ID, Key: k.Key, Locale: l.Code, Version: v.Version, Text: v.Text, Messages: msgs})
			}
			if v.Outdated(k.SourceVersion) {
				lp.Outdated++
			} else {
				lp.Approved++
			}
			id := v.ID
			item.translationID = &id
			items = append(items, item)
		}
		if len(keys) > 0 {
			lp.Percent = lp.Approved * 100 / len(keys)
		}
		plan.Locales = append(plan.Locales, lp)
	}
	return plan, items, nil
}

// Publish freezes the current source and the latest approved translation of every key and locale
// into the next release. The app downloads published releases only. An approved text that breaks
// today's constraints blocks it, and so does having nothing new. u is nil for the command line.
func (s *Service) Publish(ctx context.Context, u *tms.User, p tms.Project, notes string) (tms.Release, error) {
	return s.publish(ctx, u, p, notes, func(ctx context.Context, tx pgx.Tx) ([]planned, error) {
		plan, items, err := s.plan(ctx, tx, p)
		if err != nil {
			return nil, err
		}
		if plan.Keys == 0 {
			return nil, fail("Dự án chưa có chuỗi nào để phát hành.")
		}
		if plan.Blocked() {
			vs := []tms.Violation{{Rule: "release", Message: fmt.Sprintf("Không thể phát hành: %d bản dịch đã duyệt vi phạm ràng buộc hiện tại.", len(plan.Problems))}}
			for i, pr := range plan.Problems {
				if i == 5 {
					vs = append(vs, tms.Violation{Rule: "release", Message: "…"})
					break
				}
				vs = append(vs, tms.Violation{Rule: "release", Message: fmt.Sprintf("%s [%s] v%d: %s", pr.Key, pr.Locale, pr.Version, strings.Join(pr.Messages, " "))})
			}
			return nil, &ValidationError{Violations: vs}
		}
		return items, nil
	})
}

// Republish publishes the contents of an earlier release again under the next number, which is how
// a bad release is taken back: the app only moves to higher numbers.
func (s *Service) Republish(ctx context.Context, u *tms.User, p tms.Project, number int) (tms.Release, error) {
	old, err := s.Release(ctx, p, number)
	if err != nil {
		return tms.Release{}, err
	}
	return s.publish(ctx, u, p, fmt.Sprintf("Phát hành lại nội dung bản #%d", number), func(ctx context.Context, tx pgx.Tx) ([]planned, error) {
		return releaseItems(ctx, tx, old.ID)
	})
}

func releaseItems(ctx context.Context, q querier, releaseID int64) ([]planned, error) {
	rows, err := q.Query(ctx, "SELECT key_id, source_version_id, locale_code, translation_version_id FROM release_items WHERE release_id = $1", releaseID)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, func(r pgx.CollectableRow) (planned, error) {
		var it planned
		return it, r.Scan(&it.keyID, &it.sourceVersionID, &it.locale, &it.translationID)
	})
}

// sameItems reports whether two sets of release items would show the same texts.
func sameItems(a, b []planned) bool {
	type cell struct {
		key    int64
		locale string
	}
	type value struct{ source, translation int64 }
	index := func(items []planned) map[cell]value {
		m := make(map[cell]value, len(items))
		for _, it := range items {
			v := value{source: it.sourceVersionID}
			if it.translationID != nil {
				v.translation = *it.translationID
			}
			m[cell{it.keyID, it.locale}] = v
		}
		return m
	}
	return maps.Equal(index(a), index(b))
}

func (s *Service) publish(ctx context.Context, u *tms.User, p tms.Project, notes string, collect func(context.Context, pgx.Tx) ([]planned, error)) (tms.Release, error) {
	if u != nil {
		if err := requireOperator(*u); err != nil {
			return tms.Release{}, err
		}
	}
	number := 0
	err := pgx.BeginTxFunc(ctx, s.db, pgx.TxOptions{IsoLevel: pgx.RepeatableRead}, func(tx pgx.Tx) error {
		items, err := collect(ctx, tx)
		if err != nil {
			return err
		}
		var lastID int64
		err = tx.QueryRow(ctx, "SELECT id, number FROM releases WHERE project_id = $1 ORDER BY number DESC LIMIT 1", p.ID).Scan(&lastID, &number)
		if err != nil && !errors.Is(err, pgx.ErrNoRows) {
			return err
		}
		if err == nil {
			last, err := releaseItems(ctx, tx, lastID)
			if err != nil {
				return err
			}
			if sameItems(items, last) {
				return fail("Chưa có gì mới so với bản #%d.", number)
			}
		}
		number++
		var id int64
		err = tx.QueryRow(ctx, "INSERT INTO releases (project_id, number, notes, published_by) VALUES ($1, $2, $3, $4) RETURNING id",
			p.ID, number, strings.TrimSpace(notes), actorName(u)).Scan(&id)
		if isUnique(err) {
			return fail("Vừa có người khác phát hành. Hãy tải lại trang rồi thử lại.")
		}
		if err != nil {
			return err
		}
		rows := make([][]any, len(items))
		for i, it := range items {
			rows[i] = []any{id, it.keyID, it.locale, it.sourceVersionID, it.translationID}
		}
		if _, err := tx.CopyFrom(ctx, pgx.Identifier{"release_items"},
			[]string{"release_id", "key_id", "locale_code", "source_version_id", "translation_version_id"}, pgx.CopyFromRows(rows)); err != nil {
			return err
		}
		return audit(ctx, tx, p.ID, u, "release.publish", strings.TrimSpace(fmt.Sprintf("Phát hành bản #%d. %s", number, strings.TrimSpace(notes))))
	})
	if err != nil {
		return tms.Release{}, err
	}
	return s.Release(ctx, p, number)
}

// RecordAppBuild notes that an app version was packaged with a release. Packaging the same version
// again replaces the note.
func (s *Service) RecordAppBuild(ctx context.Context, p tms.Project, appVersion string, number int) error {
	appVersion = strings.TrimSpace(appVersion)
	if !appVersionRE.MatchString(appVersion) {
		return fail("Phiên bản app %q không hợp lệ (ví dụ 1.2.0 hoặc 1.2.0+15).", appVersion)
	}
	rel, err := s.Release(ctx, p, number)
	if err != nil {
		return err
	}
	return s.tx(ctx, func(tx pgx.Tx) error {
		if _, err := tx.Exec(ctx, `INSERT INTO app_builds (project_id, app_version, release_id) VALUES ($1, $2, $3)
			ON CONFLICT (project_id, app_version) DO UPDATE SET release_id = EXCLUDED.release_id, created_at = now()`, p.ID, appVersion, rel.ID); err != nil {
			return err
		}
		return audit(ctx, tx, p.ID, nil, "app.build", fmt.Sprintf("App %s đóng gói với bản #%d", appVersion, number))
	})
}

// ReleaseContents lists what a release shipped, in key order.
func (s *Service) ReleaseContents(ctx context.Context, rel tms.Release) ([]Shipped, error) {
	rows, err := s.db.Query(ctx, `SELECT k.id, k.key, k.description, ri.locale_code, sv.text, tv.text
		FROM release_items ri
		JOIN string_keys k ON k.id = ri.key_id
		JOIN source_versions sv ON sv.id = ri.source_version_id
		LEFT JOIN translation_versions tv ON tv.id = ri.translation_version_id
		WHERE ri.release_id = $1 ORDER BY k.position, k.id`, rel.ID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []Shipped
	index := map[int64]int{}
	for rows.Next() {
		var id int64
		var key, desc, locale, source string
		var text *string
		if err := rows.Scan(&id, &key, &desc, &locale, &source, &text); err != nil {
			return nil, err
		}
		i, ok := index[id]
		if !ok {
			i = len(out)
			index[id] = i
			out = append(out, Shipped{Key: key, Description: desc, Source: source, Placeholders: tms.Placeholders(source), Texts: map[string]string{}})
		}
		if text != nil {
			out[i].Texts[locale] = *text
		}
	}
	return out, rows.Err()
}

// ExportFiles builds the ARB files of a release: the source template with every
// message and one file per locale with its shipped translations. A locale with a script or region
// (zh_Hans) also gets a language-only file (app_zh.arb), which Flutter's gen-l10n needs as fallback.
func (s *Service) ExportFiles(ctx context.Context, p tms.Project, rel tms.Release) ([]File, error) {
	contents, err := s.ReleaseContents(ctx, rel)
	if err != nil {
		return nil, err
	}
	rows, err := s.db.Query(ctx, "SELECT DISTINCT locale_code FROM release_items WHERE release_id = $1 ORDER BY locale_code", rel.ID)
	if err != nil {
		return nil, err
	}
	locales, err := pgx.CollectRows(rows, pgx.RowTo[string])
	if err != nil {
		return nil, err
	}
	var files []File
	msgs := make([]tms.ArbMessage, len(contents))
	for i, c := range contents {
		msgs[i] = tms.ArbMessage{Key: c.Key, Text: c.Source, Description: c.Description, Placeholders: c.Placeholders}
	}
	files = append(files, File{Name: "app_" + p.SourceLocale + ".arb", Data: tms.BuildARB(p.SourceLocale, msgs, true)})
	have := map[string]bool{p.SourceLocale: true}
	for _, l := range locales {
		have[l] = true
	}
	for _, l := range locales {
		if l == p.SourceLocale {
			continue
		}
		var lm []tms.ArbMessage
		for _, c := range contents {
			if t, ok := c.Texts[l]; ok {
				lm = append(lm, tms.ArbMessage{Key: c.Key, Text: t})
			}
		}
		files = append(files, File{Name: "app_" + l + ".arb", Data: tms.BuildARB(l, lm, false)})
		if lang, _, ok := strings.Cut(l, "_"); ok && !have[lang] {
			have[lang] = true
			files = append(files, File{Name: "app_" + lang + ".arb", Data: tms.BuildARB(lang, lm, false)})
		}
	}
	sort.SliceStable(files[1:], func(i, j int) bool { return files[1+i].Name < files[1+j].Name })
	return files, nil
}

// ExportARB returns one file of a release.
func (s *Service) ExportARB(ctx context.Context, p tms.Project, rel tms.Release, name string) ([]byte, error) {
	files, err := s.ExportFiles(ctx, p, rel)
	if err != nil {
		return nil, err
	}
	for _, f := range files {
		if f.Name == name {
			return f.Data, nil
		}
	}
	return nil, ErrNotFound
}

// ExportZip packs the release's ARB files under lib/l10n/ with an l10n.yaml for gen-l10n.
func (s *Service) ExportZip(ctx context.Context, p tms.Project, rel tms.Release) ([]byte, error) {
	files, err := s.ExportFiles(ctx, p, rel)
	if err != nil {
		return nil, err
	}
	var buf bytes.Buffer
	zw := zip.NewWriter(&buf)
	write := func(name string, data []byte) error {
		w, err := zw.Create(name)
		if err != nil {
			return err
		}
		_, err = w.Write(data)
		return err
	}
	yaml := fmt.Sprintf("arb-dir: lib/l10n\ntemplate-arb-file: app_%s.arb\noutput-localization-file: app_localizations.dart\n", p.SourceLocale)
	if err := write("l10n.yaml", []byte(yaml)); err != nil {
		return nil, err
	}
	for _, f := range files {
		if err := write("lib/l10n/"+f.Name, f.Data); err != nil {
			return nil, err
		}
	}
	if err := zw.Close(); err != nil {
		return nil, err
	}
	return buf.Bytes(), nil
}
