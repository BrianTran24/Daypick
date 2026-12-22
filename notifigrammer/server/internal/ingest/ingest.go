// Package ingest is the only writer of notifications. It maps recipients, removes duplicates and
// enforces the zero-content limits for every source.
package ingest

import (
	"context"
	"encoding/json"
	"log"
	"slices"
	"strconv"
	"strings"
	"time"
	"unicode"

	"github.com/jackc/pgx/v5"

	"github.com/daypick/notifigrammer/internal/connector"
)

// Channel is the PostgreSQL notification channel; the payload is the recipient's user id.
const Channel = "notifigrammer"

// How an event reached us, stored to measure how much the live paths miss.
const (
	ViaStream = "stream"
	ViaSync   = "sync"
)

type Ingester struct {
	loc *time.Location // decides where one day's group ends
}

func New(loc *time.Location) *Ingester { return &Ingester{loc: loc} }

// Ingest stores one notification per known recipient and returns how many were new. The caller's
// transaction also carries the sync cursor, so both advance together.
func (in *Ingester) Ingest(ctx context.Context, tx pgx.Tx, source, via string, events []connector.Event) (int, error) {
	accounts := map[string]int64{}
	var ids []string
	for _, e := range events {
		ids = append(ids, e.SubjectID)
		ids = append(ids, e.Recipients...)
	}
	rows, err := tx.Query(ctx, "SELECT external_id, user_id FROM source_identities WHERE source_type = $1 AND external_id = ANY($2)", source, ids)
	if err != nil {
		return 0, err
	}
	var account string
	var user int64
	if _, err := pgx.ForEachRow(rows, []any{&account, &user}, func() error {
		accounts[account] = user
		return nil
	}); err != nil {
		return 0, err
	}

	changed := map[int64]bool{}
	created := 0
	for _, e := range events {
		target, err := json.Marshal(e.Target)
		if err != nil {
			return 0, err
		}
		group := strings.Join([]string{source, e.Type, e.GroupOn, e.OccurredAt.In(in.loc).Format(time.DateOnly)}, ":")
		// One malformed event must not block its scope forever, so it is skipped. 240 leaves room
		// for the spaces PostgreSQL adds when it prints JSONB.
		if e.ExternalID == "" || len(e.ExternalID) > 128 || len(group) > 200 || len(target) > 240 || e.OccurredAt.IsZero() {
			log.Printf("bỏ qua sự kiện %s không hợp lệ (loại %q)", source, e.Type)
			continue
		}
		self := accounts[e.SubjectID]
		var recipients []int64
		for _, r := range e.Recipients {
			if id := accounts[r]; id != 0 && id != self && r != e.SubjectID && !slices.Contains(recipients, id) {
				recipients = append(recipients, id)
			}
		}
		for _, id := range recipients {
			tag, err := tx.Exec(ctx, `INSERT INTO notifications
				(recipient_id, source_type, external_id, event_type, subject_id, subject_label, object_label,
				 context_label, target_ref, group_key, ingested_via, occurred_at)
				VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12)
				ON CONFLICT (source_type, recipient_id, external_id) DO NOTHING`,
				id, source, e.ExternalID, e.Type, e.SubjectID, label(e.SubjectLabel, 80), label(e.ObjectLabel, 64),
				label(e.ContextLabel, 80), target, group, via, e.OccurredAt)
			if err != nil {
				return 0, err
			}
			if tag.RowsAffected() > 0 {
				created++
				changed[id] = true
			}
		}
	}
	for id := range changed {
		if err := Notify(ctx, tx, id); err != nil {
			return 0, err
		}
	}
	return created, nil
}

// Notify tells every server that this person's feed changed, once tx commits.
func Notify(ctx context.Context, tx pgx.Tx, user int64) error {
	_, err := tx.Exec(ctx, "SELECT pg_notify($1, $2)", Channel, strconv.FormatInt(user, 10))
	return err
}

// label makes a name safe to store and display on one line, at most max characters.
func label(s string, max int) string {
	s = strings.Map(func(r rune) rune {
		if unicode.IsControl(r) {
			return ' '
		}
		return r
	}, strings.ToValidUTF8(s, ""))
	s = strings.TrimSpace(s)
	if r := []rune(s); len(r) > max {
		return string(r[:max-1]) + "…"
	}
	return s
}
