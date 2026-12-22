package service

import (
	"archive/zip"
	"bytes"
	"context"
	"fmt"
	"regexp"
	"sort"
	"strings"

	"github.com/jackc/pgx/v5"

	"github.com/daypick/tms/internal/tms"
)

// Plan is what distributing a release now would ship.
type Plan struct {
	Keys     int
	Locales  []LocalePlan
	Problems []Problem // approved texts that break today's constraints; they block distribution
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

// Problem is an approved text that may not be distributed.
type Problem struct {
	KeyID    int64
	Key      string
	Locale   string
	Version  int
	Text     string
	Messages []string
}

// Shipped is one key of a distributed release.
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

const releaseColumns = "id, app_version, notes, created_by, created_at, distributed_at IS NOT NULL, distributed_by, distributed_at"

func scanRelease(r pgx.Row) (tms.Release, error) {
	var rel tms.Release
	err := r.Scan(&rel.ID, &rel.AppVersion, &rel.Notes, &rel.CreatedBy, &rel.CreatedAt, &rel.Distributed, &rel.DistributedBy, &rel.DistributedAt)
	return rel, err
}

// Releases lists the project's releases, newest first.
func (s *Service) Releases(ctx context.Context, p tms.Project) ([]tms.Release, error) {
	rows, err := s.db.Query(ctx, "SELECT "+releaseColumns+" FROM releases WHERE project_id = $1 ORDER BY created_at DESC, id DESC", p.ID)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, func(r pgx.CollectableRow) (tms.Release, error) { return scanRelease(r) })
}

func (s *Service) Release(ctx context.Context, p tms.Project, appVersion string) (tms.Release, error) {
	rel, err := scanRelease(s.db.QueryRow(ctx, "SELECT "+releaseColumns+" FROM releases WHERE project_id = $1 AND app_version = $2", p.ID, appVersion))
	return rel, notFound(err)
}

// CreateRelease adds a draft release for an app version. Nothing is frozen until it is distributed.
func (s *Service) CreateRelease(ctx context.Context, u tms.User, p tms.Project, appVersion, notes string) (tms.Release, error) {
	if err := requireOperator(u); err != nil {
		return tms.Release{}, err
	}
	appVersion = strings.TrimSpace(appVersion)
	if !appVersionRE.MatchString(appVersion) {
		return tms.Release{}, fail("Phiên bản app %q không hợp lệ (ví dụ 1.2.0 hoặc 1.2.0+15).", appVersion)
	}
	var rel tms.Release
	err := s.tx(ctx, func(tx pgx.Tx) error {
		var err error
		rel, err = scanRelease(tx.QueryRow(ctx, "INSERT INTO releases (project_id, app_version, notes, created_by) VALUES ($1, $2, $3, $4) RETURNING "+releaseColumns,
			p.ID, appVersion, strings.TrimSpace(notes), actorName(&u)))
		if isUnique(err) {
			return fail("Đã có bản phát hành %s.", appVersion)
		}
		if err != nil {
			return err
		}
		return audit(ctx, tx, p.ID, &u, "release.create", "Tạo bản phát hành "+appVersion)
	})
	return rel, err
}

// planned is one key and locale of a plan.
type planned struct {
	keyID, sourceVersionID int64
	locale                 string
	translationID          *int64
}

// Preview computes what distributing now would ship.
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

// Distribute freezes the current source and the latest approved translation of every key and
// locale into the release, so each of those versions is marked as shipped in this app version.
// An approved text that breaks today's constraints blocks it.
func (s *Service) Distribute(ctx context.Context, u tms.User, p tms.Project, releaseID int64) error {
	if err := requireOperator(u); err != nil {
		return err
	}
	return pgx.BeginTxFunc(ctx, s.db, pgx.TxOptions{IsoLevel: pgx.RepeatableRead}, func(tx pgx.Tx) error {
		rel, err := scanRelease(tx.QueryRow(ctx, "SELECT "+releaseColumns+" FROM releases WHERE id = $1 AND project_id = $2 FOR UPDATE", releaseID, p.ID))
		if err != nil {
			return notFound(err)
		}
		if rel.Distributed {
			return fail("Bản %s đã được phân phối; nội dung đã cố định.", rel.AppVersion)
		}
		plan, items, err := s.plan(ctx, tx, p)
		if err != nil {
			return err
		}
		if plan.Blocked() {
			var vs []tms.Violation
			vs = append(vs, tms.Violation{Rule: "release", Message: fmt.Sprintf("Không thể phân phối %s: %d bản dịch đã duyệt vi phạm ràng buộc hiện tại.", rel.AppVersion, len(plan.Problems))})
			for i, pr := range plan.Problems {
				if i == 5 {
					vs = append(vs, tms.Violation{Rule: "release", Message: "…"})
					break
				}
				vs = append(vs, tms.Violation{Rule: "release", Message: fmt.Sprintf("%s [%s] v%d: %s", pr.Key, pr.Locale, pr.Version, strings.Join(pr.Messages, " "))})
			}
			return &ValidationError{Violations: vs}
		}
		if plan.Keys == 0 {
			return fail("Dự án chưa có chuỗi nào để phân phối.")
		}
		rows := make([][]any, len(items))
		for i, it := range items {
			rows[i] = []any{rel.ID, it.keyID, it.locale, it.sourceVersionID, it.translationID}
		}
		if _, err := tx.CopyFrom(ctx, pgx.Identifier{"release_items"},
			[]string{"release_id", "key_id", "locale_code", "source_version_id", "translation_version_id"}, pgx.CopyFromRows(rows)); err != nil {
			return err
		}
		if _, err := tx.Exec(ctx, "UPDATE releases SET distributed_at = now(), distributed_by = $2 WHERE id = $1", rel.ID, actorName(&u)); err != nil {
			return err
		}
		var parts []string
		for _, l := range plan.Locales {
			parts = append(parts, fmt.Sprintf("%s %d/%d", l.Locale.Code, l.Approved+l.Outdated, plan.Keys))
		}
		return audit(ctx, tx, p.ID, &u, "release.distribute", fmt.Sprintf("Phân phối %s: %d chuỗi; %s", rel.AppVersion, plan.Keys, strings.Join(parts, ", ")))
	})
}

// ReleaseContents lists what a distributed release shipped, in key order.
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

// ExportFiles builds the ARB files of a distributed release: the source template with every
// message and one file per locale with its shipped translations. A locale with a script or region
// (zh_Hans) also gets a language-only file (app_zh.arb), which Flutter's gen-l10n needs as fallback.
func (s *Service) ExportFiles(ctx context.Context, p tms.Project, rel tms.Release) ([]File, error) {
	if !rel.Distributed {
		return nil, fail("Bản %s chưa được phân phối.", rel.AppVersion)
	}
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

// ExportARB returns one file of a distributed release.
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
