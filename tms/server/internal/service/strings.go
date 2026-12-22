package service

import (
	"context"
	"errors"
	"fmt"
	"regexp"
	"strings"

	"github.com/jackc/pgx/v5"

	"github.com/daypick/tms/internal/tms"
)

// State of a key in one locale, from its latest translation version.
type State string

const (
	StateMissing  State = "missing"  // no translation yet
	StatePending  State = "pending"  // latest version waits for review
	StateRejected State = "rejected" // latest version was sent back
	StateOutdated State = "outdated" // latest version is approved but the source changed since
	StateApproved State = "approved" // latest version is approved and current
)

func stateOf(latest *tms.TranslationVersion, sourceVersion int) State {
	switch {
	case latest == nil:
		return StateMissing
	case latest.Status == tms.StatusRejected:
		return StateRejected
	case latest.Status == tms.StatusPending:
		return StatePending
	case latest.Outdated(sourceVersion):
		return StateOutdated
	default:
		return StateApproved
	}
}

// Row is one key in the list of a locale.
type Row struct {
	Key         tms.Key
	Latest      *tms.TranslationVersion
	State       State
	Constraints tms.Constraints // effective for the locale
	Violations  []tms.Violation // of the latest text against today's constraints
}

// Stats counts a locale's keys by state.
type Stats struct {
	Locale                                                         tms.Locale
	Total, Approved, Pending, Missing, Outdated, Rejected, Percent int
	Violations                                                     int
}

// Detail is everything the editor shows for one key and locale.
type Detail struct {
	Key        tms.Key
	Locale     string
	State      State
	History    []tms.TranslationVersion // newest first
	Sources    []tms.SourceVersion      // newest first
	Shared     tms.Constraints          // for every locale
	Own        tms.Constraints          // for this locale only
	Effective  tms.Constraints
	Others     map[string]string // latest text in the other target locales
	OtherOrder []string
}

var keyRE = regexp.MustCompile(`^[a-zA-Z][a-zA-Z0-9_]*$`)

const keyColumns = `k.id, k.key, k.description, k.placeholders, k.current_source_version,
	COALESCE(sv.text, ''), k.archived_at IS NOT NULL, k.updated_at`

const keyFrom = `string_keys k LEFT JOIN source_versions sv ON sv.key_id = k.id AND sv.version = k.current_source_version`

func scanKey(r pgx.Row) (tms.Key, error) {
	var k tms.Key
	err := r.Scan(&k.ID, &k.Key, &k.Description, &k.Placeholders, &k.SourceVersion, &k.SourceText, &k.Archived, &k.UpdatedAt)
	return k, err
}

func (s *Service) keys(ctx context.Context, q querier, p tms.Project) ([]tms.Key, error) {
	rows, err := q.Query(ctx, "SELECT "+keyColumns+" FROM "+keyFrom+
		" WHERE k.project_id = $1 AND k.archived_at IS NULL ORDER BY k.position, k.id", p.ID)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, func(r pgx.CollectableRow) (tms.Key, error) { return scanKey(r) })
}

func (s *Service) key(ctx context.Context, q querier, p tms.Project, id int64, lock bool) (tms.Key, error) {
	sql := "SELECT " + keyColumns + " FROM " + keyFrom + " WHERE k.project_id = $1 AND k.id = $2"
	if lock {
		sql += " FOR UPDATE OF k"
	}
	k, err := scanKey(q.QueryRow(ctx, sql, p.ID, id))
	return k, notFound(err)
}

// constraintSet holds the shared ("") and per-locale constraints of keys.
type constraintSet map[int64]map[string]tms.Constraints

func (c constraintSet) effective(keyID int64, locale string) tms.Constraints {
	m := c[keyID]
	return m[""].Merge(m[locale])
}

func (s *Service) constraints(ctx context.Context, q querier, p tms.Project, keyID int64) (constraintSet, error) {
	sql := `SELECT c.key_id, c.locale_code, c.min_length, c.max_length, c.max_lines, c.pattern
		FROM key_constraints c JOIN string_keys k ON k.id = c.key_id WHERE k.project_id = $1`
	args := []any{p.ID}
	if keyID != 0 {
		sql += " AND c.key_id = $2"
		args = append(args, keyID)
	}
	rows, err := q.Query(ctx, sql, args...)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := constraintSet{}
	for rows.Next() {
		var id int64
		var locale string
		var c tms.Constraints
		if err := rows.Scan(&id, &locale, &c.MinLength, &c.MaxLength, &c.MaxLines, &c.Pattern); err != nil {
			return nil, err
		}
		if out[id] == nil {
			out[id] = map[string]tms.Constraints{}
		}
		out[id][locale] = c
	}
	return out, rows.Err()
}

const versionColumns = `v.id, v.key_id, v.locale_code, v.version, v.text, v.source_version, v.status,
	v.created_by, v.created_at, v.reviewed_by, v.reviewed_at, v.review_note`

func scanVersion(r pgx.Row) (tms.TranslationVersion, error) {
	var v tms.TranslationVersion
	err := r.Scan(&v.ID, &v.KeyID, &v.Locale, &v.Version, &v.Text, &v.SourceVersion, &v.Status,
		&v.CreatedBy, &v.CreatedAt, &v.ReviewedBy, &v.ReviewedAt, &v.ReviewNote)
	return v, err
}

// latest returns the newest translation version of every key of the project in locale; with
// approvedOnly, the newest approved one.
func (s *Service) latest(ctx context.Context, q querier, p tms.Project, locale string, approvedOnly bool) (map[int64]tms.TranslationVersion, error) {
	cond := ""
	if approvedOnly {
		cond = " AND v.status = 'approved'"
	}
	rows, err := q.Query(ctx, `SELECT DISTINCT ON (v.key_id) `+versionColumns+`
		FROM translation_versions v JOIN string_keys k ON k.id = v.key_id
		WHERE k.project_id = $1 AND v.locale_code = $2`+cond+`
		ORDER BY v.key_id, v.version DESC`, p.ID, locale)
	if err != nil {
		return nil, err
	}
	list, err := pgx.CollectRows(rows, func(r pgx.CollectableRow) (tms.TranslationVersion, error) { return scanVersion(r) })
	if err != nil {
		return nil, err
	}
	out := make(map[int64]tms.TranslationVersion, len(list))
	for _, v := range list {
		out[v.KeyID] = v
	}
	return out, nil
}

// Rows lists the project's keys in use with their state in locale.
func (s *Service) Rows(ctx context.Context, p tms.Project, locale string) ([]Row, error) {
	keys, err := s.keys(ctx, s.db, p)
	if err != nil {
		return nil, err
	}
	latest, err := s.latest(ctx, s.db, p, locale, false)
	if err != nil {
		return nil, err
	}
	cs, err := s.constraints(ctx, s.db, p, 0)
	if err != nil {
		return nil, err
	}
	out := make([]Row, len(keys))
	for i, k := range keys {
		r := Row{Key: k, Constraints: cs.effective(k.ID, locale)}
		if v, ok := latest[k.ID]; ok {
			r.Latest = &v
			r.Violations = tms.Validate(v.Text, k.Placeholders, r.Constraints)
		}
		r.State = stateOf(r.Latest, k.SourceVersion)
		out[i] = r
	}
	return out, nil
}

// Filter keeps the rows matching a filter name and a search text.
func Filter(rows []Row, filter, query string) []Row {
	query = strings.ToLower(strings.TrimSpace(query))
	var out []Row
	for _, r := range rows {
		ok := false
		switch filter {
		case "todo":
			ok = r.State != StateApproved || len(r.Violations) > 0
		case "violations":
			ok = len(r.Violations) > 0
		case "missing", "pending", "rejected", "outdated", "approved":
			ok = string(r.State) == filter
		default:
			ok = true
		}
		if ok && query != "" {
			text := ""
			if r.Latest != nil {
				text = r.Latest.Text
			}
			ok = strings.Contains(strings.ToLower(r.Key.Key), query) ||
				strings.Contains(strings.ToLower(r.Key.SourceText), query) ||
				strings.Contains(strings.ToLower(text), query)
		}
		if ok {
			out = append(out, r)
		}
	}
	return out
}

// Stats counts the keys of every target locale by state.
func (s *Service) Stats(ctx context.Context, p tms.Project) ([]Stats, error) {
	targets, err := s.TargetLocales(ctx, p)
	if err != nil {
		return nil, err
	}
	var out []Stats
	for _, l := range targets {
		rows, err := s.Rows(ctx, p, l.Code)
		if err != nil {
			return nil, err
		}
		st := Stats{Locale: l, Total: len(rows)}
		for _, r := range rows {
			switch r.State {
			case StateApproved:
				st.Approved++
			case StatePending:
				st.Pending++
			case StateMissing:
				st.Missing++
			case StateOutdated:
				st.Outdated++
			case StateRejected:
				st.Rejected++
			}
			if len(r.Violations) > 0 {
				st.Violations++
			}
		}
		if st.Total > 0 {
			st.Percent = st.Approved * 100 / st.Total
		}
		out = append(out, st)
	}
	return out, nil
}

// releasesOf maps version ids to the releases that carry them, oldest first, each with the app
// versions packaged with it: "#3" or "#3 · app 1.1.0".
func (s *Service) releasesOf(ctx context.Context, column string, ids []int64) (map[int64][]string, error) {
	out := map[int64][]string{}
	if len(ids) == 0 {
		return out, nil
	}
	rows, err := s.db.Query(ctx, `SELECT DISTINCT ri.`+column+`, r.number,
			COALESCE((SELECT string_agg(b.app_version, ', ' ORDER BY b.created_at) FROM app_builds b WHERE b.release_id = r.id), '')
		FROM release_items ri JOIN releases r ON r.id = ri.release_id
		WHERE ri.`+column+` = ANY($1) ORDER BY r.number`, ids)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	for rows.Next() {
		var id int64
		var number int
		var apps string
		if err := rows.Scan(&id, &number, &apps); err != nil {
			return nil, err
		}
		label := fmt.Sprintf("#%d", number)
		if apps != "" {
			label += " · app " + apps
		}
		out[id] = append(out[id], label)
	}
	return out, rows.Err()
}

// Detail loads a key with its versions and constraints in locale.
func (s *Service) Detail(ctx context.Context, p tms.Project, id int64, locale string) (Detail, error) {
	k, err := s.key(ctx, s.db, p, id, false)
	if err != nil {
		return Detail{}, err
	}
	d := Detail{Key: k, Locale: locale, Others: map[string]string{}}

	rows, err := s.db.Query(ctx, "SELECT "+versionColumns+" FROM translation_versions v WHERE v.key_id = $1 AND v.locale_code = $2 ORDER BY v.version DESC", id, locale)
	if err != nil {
		return Detail{}, err
	}
	d.History, err = pgx.CollectRows(rows, func(r pgx.CollectableRow) (tms.TranslationVersion, error) { return scanVersion(r) })
	if err != nil {
		return Detail{}, err
	}
	ids := make([]int64, len(d.History))
	for i, v := range d.History {
		ids[i] = v.ID
	}
	rel, err := s.releasesOf(ctx, "translation_version_id", ids)
	if err != nil {
		return Detail{}, err
	}
	for i := range d.History {
		d.History[i].Releases = rel[d.History[i].ID]
	}
	if len(d.History) > 0 {
		d.State = stateOf(&d.History[0], k.SourceVersion)
	} else {
		d.State = StateMissing
	}

	rows, err = s.db.Query(ctx, "SELECT id, version, text, created_by, created_at FROM source_versions WHERE key_id = $1 ORDER BY version DESC", id)
	if err != nil {
		return Detail{}, err
	}
	d.Sources, err = pgx.CollectRows(rows, func(r pgx.CollectableRow) (tms.SourceVersion, error) {
		var sv tms.SourceVersion
		return sv, r.Scan(&sv.ID, &sv.Version, &sv.Text, &sv.CreatedBy, &sv.CreatedAt)
	})
	if err != nil {
		return Detail{}, err
	}
	ids = ids[:0]
	for _, sv := range d.Sources {
		ids = append(ids, sv.ID)
	}
	if rel, err = s.releasesOf(ctx, "source_version_id", ids); err != nil {
		return Detail{}, err
	}
	for i := range d.Sources {
		d.Sources[i].Releases = rel[d.Sources[i].ID]
	}

	cs, err := s.constraints(ctx, s.db, p, id)
	if err != nil {
		return Detail{}, err
	}
	d.Shared, d.Own = cs[id][""], cs[id][locale]
	d.Effective = d.Shared.Merge(d.Own)

	targets, err := s.TargetLocales(ctx, p)
	if err != nil {
		return Detail{}, err
	}
	for _, l := range targets {
		if l.Code == locale {
			continue
		}
		var text string
		err := s.db.QueryRow(ctx, "SELECT text FROM translation_versions WHERE key_id = $1 AND locale_code = $2 ORDER BY version DESC LIMIT 1", id, l.Code).Scan(&text)
		if errors.Is(err, pgx.ErrNoRows) {
			continue
		}
		if err != nil {
			return Detail{}, err
		}
		d.Others[l.Code] = text
		d.OtherOrder = append(d.OtherOrder, l.Code)
	}
	return d, nil
}

// SaveTranslation stores text as the next version of the key in locale. A translator's version
// waits for review; an operator's is approved at once. Text that breaks the key's constraints or
// placeholders is refused with a ValidationError. It reports false, and stores nothing, when the
// text is the same as the latest version.
func (s *Service) SaveTranslation(ctx context.Context, u tms.User, p tms.Project, id int64, locale, text string) (tms.TranslationVersion, bool, error) {
	return s.saveTranslation(ctx, &u, p, id, locale, normalize(text), u.Role.CanOperate(), true)
}

func (s *Service) saveTranslation(ctx context.Context, u *tms.User, p tms.Project, id int64, locale, text string, approve, check bool) (tms.TranslationVersion, bool, error) {
	if ok, err := s.isTarget(ctx, p, locale); err != nil {
		return tms.TranslationVersion{}, false, err
	} else if !ok {
		return tms.TranslationVersion{}, false, fail("Ngôn ngữ %q không phải ngôn ngữ dịch của dự án.", locale)
	}
	if u != nil && !u.CanTranslate(locale) {
		return tms.TranslationVersion{}, false, ErrForbidden
	}
	var out tms.TranslationVersion
	created := false
	err := s.tx(ctx, func(tx pgx.Tx) error {
		var err error
		out, created, err = s.saveTranslationTx(ctx, tx, u, p, id, locale, text, 0, approve, check)
		return err
	})
	return out, created, err
}

// sourceVersion is the source version the text translates; 0 means the current one.
func (s *Service) saveTranslationTx(ctx context.Context, tx pgx.Tx, u *tms.User, p tms.Project, id int64, locale, text string, sourceVersion int, approve, check bool) (tms.TranslationVersion, bool, error) {
	k, err := s.key(ctx, tx, p, id, true)
	if err != nil {
		return tms.TranslationVersion{}, false, err
	}
	if sourceVersion <= 0 || sourceVersion > k.SourceVersion {
		sourceVersion = k.SourceVersion
	}
	if k.Archived {
		return tms.TranslationVersion{}, false, fail("Chuỗi %s đã ngừng sử dụng.", k.Key)
	}
	cs, err := s.constraints(ctx, tx, p, id)
	if err != nil {
		return tms.TranslationVersion{}, false, err
	}
	if v := tms.Validate(text, k.Placeholders, cs.effective(id, locale)); len(v) > 0 && check {
		return tms.TranslationVersion{}, false, &ValidationError{Violations: v}
	}
	status := tms.StatusPending
	if approve {
		status = tms.StatusApproved
	}
	latest, err := scanVersion(tx.QueryRow(ctx, "SELECT "+versionColumns+` FROM translation_versions v
		WHERE v.key_id = $1 AND v.locale_code = $2 ORDER BY v.version DESC LIMIT 1`, id, locale))
	hasLatest := err == nil
	if err != nil && !errors.Is(err, pgx.ErrNoRows) {
		return tms.TranslationVersion{}, false, err
	}
	if hasLatest && latest.Text == text && latest.SourceVersion == sourceVersion &&
		(latest.Status == status || latest.Status == tms.StatusApproved) {
		return latest, false, nil
	}
	next := 1
	if hasLatest {
		next = latest.Version + 1
	}
	reviewer := ""
	if approve {
		reviewer = actorName(u)
	}
	v, err := scanVersion(tx.QueryRow(ctx, `INSERT INTO translation_versions AS v
		(key_id, locale_code, version, text, source_version, status, created_by, reviewed_by, reviewed_at)
		VALUES ($1, $2, $3, $4, $5, $6, $7, $8, CASE WHEN $8 = '' THEN NULL ELSE now() END)
		RETURNING `+versionColumns, id, locale, next, text, sourceVersion, status, actorName(u), reviewer))
	if err != nil {
		return tms.TranslationVersion{}, false, err
	}
	if err := audit(ctx, tx, p.ID, u, "translation.save", fmt.Sprintf("%s [%s] v%d (%s): %s", k.Key, locale, v.Version, status, text)); err != nil {
		return tms.TranslationVersion{}, false, err
	}
	return v, true, nil
}

// Review approves or rejects a pending version. Approval re-checks today's constraints; rejection
// needs a note for the translator.
func (s *Service) Review(ctx context.Context, u tms.User, p tms.Project, versionID int64, approve bool, note string) error {
	if err := requireOperator(u); err != nil {
		return err
	}
	note = strings.TrimSpace(note)
	if !approve && note == "" {
		return fail("Hãy ghi lý do khi trả lại bản dịch.")
	}
	return s.tx(ctx, func(tx pgx.Tx) error {
		v, err := scanVersion(tx.QueryRow(ctx, "SELECT "+versionColumns+` FROM translation_versions v
			JOIN string_keys k ON k.id = v.key_id WHERE v.id = $1 AND k.project_id = $2 FOR UPDATE OF v`, versionID, p.ID))
		if err != nil {
			return notFound(err)
		}
		if v.Status != tms.StatusPending {
			return fail("Phiên bản v%d đã được xử lý.", v.Version)
		}
		k, err := s.key(ctx, tx, p, v.KeyID, false)
		if err != nil {
			return err
		}
		status := tms.StatusRejected
		if approve {
			cs, err := s.constraints(ctx, tx, p, k.ID)
			if err != nil {
				return err
			}
			if vs := tms.Validate(v.Text, k.Placeholders, cs.effective(k.ID, v.Locale)); len(vs) > 0 {
				return &ValidationError{Violations: append([]tms.Violation{{Rule: "review", Message: "Không thể duyệt:"}}, vs...)}
			}
			status = tms.StatusApproved
		}
		if _, err := tx.Exec(ctx, `UPDATE translation_versions SET status = $2, reviewed_by = $3, reviewed_at = now(), review_note = $4
			WHERE id = $1`, v.ID, status, actorName(&u), note); err != nil {
			return err
		}
		return audit(ctx, tx, p.ID, &u, "translation.review", fmt.Sprintf("%s [%s] v%d: %s %s", k.Key, v.Locale, v.Version, status, note))
	})
}

// ApprovePending approves every translation of locale whose latest version waits for review, except
// those that break a constraint. It returns how many were approved and how many were left. u is nil
// for the command line.
func (s *Service) ApprovePending(ctx context.Context, u *tms.User, p tms.Project, locale string) (approved, left int, err error) {
	if u != nil {
		if err := requireOperator(*u); err != nil {
			return 0, 0, err
		}
	}
	if ok, err := s.isTarget(ctx, p, locale); err != nil {
		return 0, 0, err
	} else if !ok {
		return 0, 0, fail("Ngôn ngữ %q không phải ngôn ngữ dịch của dự án.", locale)
	}
	err = s.tx(ctx, func(tx pgx.Tx) error {
		approved, left = 0, 0
		keys, err := s.keys(ctx, tx, p)
		if err != nil {
			return err
		}
		latest, err := s.latest(ctx, tx, p, locale, false)
		if err != nil {
			return err
		}
		cs, err := s.constraints(ctx, tx, p, 0)
		if err != nil {
			return err
		}
		var ids []int64
		for _, k := range keys {
			v, ok := latest[k.ID]
			if !ok || v.Status != tms.StatusPending {
				continue
			}
			if len(tms.Validate(v.Text, k.Placeholders, cs.effective(k.ID, locale))) > 0 {
				left++
				continue
			}
			ids = append(ids, v.ID)
		}
		// Someone may have reviewed one meanwhile: only pending ones change.
		tag, err := tx.Exec(ctx, `UPDATE translation_versions SET status = 'approved', reviewed_by = $2, reviewed_at = now()
			WHERE id = ANY($1) AND status = 'pending'`, ids, actorName(u))
		if err != nil {
			return err
		}
		approved = int(tag.RowsAffected())
		if approved == 0 {
			return nil
		}
		return audit(ctx, tx, p.ID, u, "translation.approve_all", fmt.Sprintf("Duyệt %d bản dịch %s cùng lúc; %d bản vi phạm ràng buộc được giữ lại", approved, locale, left))
	})
	return approved, left, err
}

// SetConstraints replaces a key's constraints for every locale (scope "") or for one locale.
// Empty constraints remove the row.
func (s *Service) SetConstraints(ctx context.Context, u tms.User, p tms.Project, id int64, scope string, c tms.Constraints) error {
	if err := requireOperator(u); err != nil {
		return err
	}
	return s.tx(ctx, func(tx pgx.Tx) error { return s.setConstraintsTx(ctx, tx, &u, p, id, scope, c) })
}

func (s *Service) setConstraintsTx(ctx context.Context, tx pgx.Tx, u *tms.User, p tms.Project, id int64, scope string, c tms.Constraints) error {
	if err := c.Check(); err != nil {
		return &Error{Message: strings.ToUpper(err.Error()[:1]) + err.Error()[1:] + "."}
	}
	if scope != "" {
		var ok bool
		if err := tx.QueryRow(ctx, "SELECT EXISTS (SELECT 1 FROM locales WHERE project_id = $1 AND code = $2)", p.ID, scope).Scan(&ok); err != nil {
			return err
		}
		if !ok {
			return fail("Ngôn ngữ %q không có trong dự án.", scope)
		}
	}
	k, err := s.key(ctx, tx, p, id, true)
	if err != nil {
		return err
	}
	if c.Empty() {
		_, err = tx.Exec(ctx, "DELETE FROM key_constraints WHERE key_id = $1 AND locale_code = $2", id, scope)
	} else {
		_, err = tx.Exec(ctx, `INSERT INTO key_constraints (key_id, locale_code, min_length, max_length, max_lines, pattern, updated_by)
			VALUES ($1, $2, $3, $4, $5, $6, $7)
			ON CONFLICT (key_id, locale_code) DO UPDATE SET min_length = EXCLUDED.min_length, max_length = EXCLUDED.max_length,
			max_lines = EXCLUDED.max_lines, pattern = EXCLUDED.pattern, updated_by = EXCLUDED.updated_by, updated_at = now()`,
			id, scope, c.MinLength, c.MaxLength, c.MaxLines, c.Pattern, actorName(u))
	}
	if err != nil {
		return err
	}
	where := "mọi ngôn ngữ"
	if scope != "" {
		where = scope
	}
	desc := c.Describe()
	if desc == "" {
		desc = "không ràng buộc"
	}
	return audit(ctx, tx, p.ID, u, "constraints.set", fmt.Sprintf("%s (%s): %s", k.Key, where, desc))
}

// UpdateSource changes a key's source text, which becomes its next source version, and its description.
func (s *Service) UpdateSource(ctx context.Context, u tms.User, p tms.Project, id int64, text, description string) error {
	if err := requireOperator(u); err != nil {
		return err
	}
	text = normalize(text)
	if strings.TrimSpace(text) == "" {
		return fail("Bản gốc không được trống.")
	}
	return s.tx(ctx, func(tx pgx.Tx) error {
		k, err := s.key(ctx, tx, p, id, true)
		if err != nil {
			return err
		}
		_, err = s.setSourceTx(ctx, tx, &u, p, k, text, strings.TrimSpace(description))
		return err
	})
}

// setSourceTx writes a new source version when text changed, and the description. It reports
// whether anything changed. k must be locked.
func (s *Service) setSourceTx(ctx context.Context, tx pgx.Tx, u *tms.User, p tms.Project, k tms.Key, text, description string) (bool, error) {
	changed := false
	if text != k.SourceText || k.SourceVersion == 0 {
		next := k.SourceVersion + 1
		if _, err := tx.Exec(ctx, "INSERT INTO source_versions (key_id, version, text, created_by) VALUES ($1, $2, $3, $4)",
			k.ID, next, text, actorName(u)); err != nil {
			return false, err
		}
		if _, err := tx.Exec(ctx, "UPDATE string_keys SET current_source_version = $2, placeholders = $3, updated_at = now() WHERE id = $1",
			k.ID, next, nonNil(tms.Placeholders(text))); err != nil {
			return false, err
		}
		if err := audit(ctx, tx, p.ID, u, "source.update", fmt.Sprintf("%s: nguồn v%d: %s", k.Key, next, text)); err != nil {
			return false, err
		}
		changed = true
	}
	if description != k.Description {
		if _, err := tx.Exec(ctx, "UPDATE string_keys SET description = $2, updated_at = now() WHERE id = $1", k.ID, description); err != nil {
			return false, err
		}
		changed = true
	}
	return changed, nil
}

func nonNil(s []string) []string {
	if s == nil {
		return []string{}
	}
	return s
}

// CreateKey adds a key with its first source version.
func (s *Service) CreateKey(ctx context.Context, u tms.User, p tms.Project, key, text, description string) (int64, error) {
	if err := requireOperator(u); err != nil {
		return 0, err
	}
	var id int64
	err := s.tx(ctx, func(tx pgx.Tx) error {
		var err error
		id, err = s.createKeyTx(ctx, tx, &u, p, key, normalize(text), strings.TrimSpace(description))
		return err
	})
	return id, err
}

func (s *Service) createKeyTx(ctx context.Context, tx pgx.Tx, u *tms.User, p tms.Project, key, text, description string) (int64, error) {
	key = strings.TrimSpace(key)
	if !keyRE.MatchString(key) {
		return 0, fail("Khoá %q không hợp lệ: bắt đầu bằng chữ cái, chỉ gồm chữ, số và _.", key)
	}
	if strings.TrimSpace(text) == "" {
		return 0, fail("Bản gốc của %s không được trống.", key)
	}
	var id int64
	err := tx.QueryRow(ctx, `INSERT INTO string_keys (project_id, key, description, position)
		VALUES ($1, $2, $3, (SELECT COALESCE(MAX(position), 0) + 1 FROM string_keys WHERE project_id = $1)) RETURNING id`,
		p.ID, key, description).Scan(&id)
	if isUnique(err) {
		return 0, fail("Khoá %s đã tồn tại.", key)
	}
	if err != nil {
		return 0, err
	}
	if err := audit(ctx, tx, p.ID, u, "key.create", "Thêm chuỗi "+key); err != nil {
		return 0, err
	}
	_, err = s.setSourceTx(ctx, tx, u, p, tms.Key{ID: id, Key: key, Description: description}, text, description)
	return id, err
}

// SetArchived stops or resumes using a key. Archived keys are left out of lists and releases.
func (s *Service) SetArchived(ctx context.Context, u tms.User, p tms.Project, id int64, archived bool) error {
	if err := requireOperator(u); err != nil {
		return err
	}
	return s.tx(ctx, func(tx pgx.Tx) error { return s.setArchivedTx(ctx, tx, &u, p, id, archived) })
}

func (s *Service) setArchivedTx(ctx context.Context, tx pgx.Tx, u *tms.User, p tms.Project, id int64, archived bool) error {
	k, err := s.key(ctx, tx, p, id, true)
	if err != nil {
		return err
	}
	if k.Archived == archived {
		return nil
	}
	if _, err := tx.Exec(ctx, "UPDATE string_keys SET archived_at = CASE WHEN $2 THEN now() END, updated_at = now() WHERE id = $1", id, archived); err != nil {
		return err
	}
	action := "Dùng lại chuỗi "
	if archived {
		action = "Ngừng sử dụng chuỗi "
	}
	return audit(ctx, tx, p.ID, u, "key.archive", action+k.Key)
}
