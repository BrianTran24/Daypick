// Package feed reads and marks one person's notifications.
package feed

import (
	"context"
	"encoding/json"
	"errors"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/daypick/notifigrammer/internal/grammar"
	"github.com/daypick/notifigrammer/internal/ingest"
)

var ErrNotFound = errors.New("không tìm thấy thông báo")

type Feed struct {
	pool      *pgxpool.Pool
	templates grammar.Templates
}

func New(pool *pgxpool.Pool, t grammar.Templates) *Feed { return &Feed{pool, t} }

// Item is one group. ID is its newest notification, and also the page cursor.
type Item struct {
	ID         int64             `json:"id"`
	Source     string            `json:"source"`
	EventType  string            `json:"event_type"`
	Segments   []grammar.Segment `json:"segments"`
	Events     int               `json:"events"`
	Unread     int               `json:"unread"`
	Target     json.RawMessage   `json:"target_ref"`
	URL        string            `json:"url"` // the original; filled in by the API
	OccurredAt time.Time         `json:"occurred_at"`
}

// List returns groups older than before (0 for the first page), newest first.
func (f *Feed) List(ctx context.Context, user int64, locale string, before int64, limit int, unreadOnly bool) ([]Item, error) {
	rows, err := f.pool.Query(ctx, `
		WITH g AS (
			SELECT group_key, max(id) AS last_id, count(*) AS events, count(DISTINCT subject_id) AS actors,
			       count(*) FILTER (WHERE read_at IS NULL) AS unread
			FROM notifications WHERE recipient_id = $1
			GROUP BY group_key
			HAVING ($2::bigint = 0 OR max(id) < $2) AND (NOT $4::boolean OR count(*) FILTER (WHERE read_at IS NULL) > 0)
			ORDER BY last_id DESC LIMIT $3
		)
		SELECT n.id, n.source_type, n.event_type, n.object_label, n.context_label, n.target_ref, n.occurred_at,
		       g.events, g.actors, g.unread,
		       ARRAY(SELECT s.subject_label FROM (
		           SELECT DISTINCT ON (subject_id) subject_label, id FROM notifications
		           WHERE recipient_id = $1 AND group_key = g.group_key ORDER BY subject_id, id DESC) s
		         ORDER BY s.id DESC LIMIT 2)
		FROM g JOIN notifications n ON n.id = g.last_id
		ORDER BY g.last_id DESC`, user, before, limit, unreadOnly)
	if err != nil {
		return nil, err
	}
	items := []Item{}
	for rows.Next() {
		var it Item
		s := grammar.Sentence{Locale: locale}
		if err := rows.Scan(&it.ID, &it.Source, &it.EventType, &s.Object, &s.Context, &it.Target, &it.OccurredAt,
			&it.Events, &s.Actors, &it.Unread, &s.Subjects); err != nil {
			rows.Close()
			return nil, err
		}
		s.Source, s.Event = it.Source, it.EventType
		it.Segments = f.templates.Render(s)
		items = append(items, it)
	}
	return items, rows.Err()
}

// Unread counts groups with something unread.
func (f *Feed) Unread(ctx context.Context, user int64) (n int, err error) {
	err = f.pool.QueryRow(ctx, "SELECT count(DISTINCT group_key) FROM notifications WHERE recipient_id = $1 AND read_at IS NULL", user).Scan(&n)
	return
}

// MarkRead marks the group containing id, up to id, so anything that arrived since stays unread.
func (f *Feed) MarkRead(ctx context.Context, user, id int64) error {
	return pgx.BeginFunc(ctx, f.pool, func(tx pgx.Tx) error {
		var group string
		err := tx.QueryRow(ctx, "SELECT group_key FROM notifications WHERE id = $1 AND recipient_id = $2", id, user).Scan(&group)
		if errors.Is(err, pgx.ErrNoRows) {
			return ErrNotFound
		} else if err != nil {
			return err
		}
		return mark(ctx, tx, user, "UPDATE notifications SET read_at = now() WHERE recipient_id = $1 AND id <= $2 AND read_at IS NULL AND group_key = $3", id, group)
	})
}

// MarkAllRead marks everything up to id.
func (f *Feed) MarkAllRead(ctx context.Context, user, upTo int64) error {
	return pgx.BeginFunc(ctx, f.pool, func(tx pgx.Tx) error {
		return mark(ctx, tx, user, "UPDATE notifications SET read_at = now() WHERE recipient_id = $1 AND id <= $2 AND read_at IS NULL", upTo)
	})
}

// mark runs the update and refreshes the person's other devices when it changed something.
func mark(ctx context.Context, tx pgx.Tx, user int64, sql string, args ...any) error {
	tag, err := tx.Exec(ctx, sql, append([]any{user}, args...)...)
	if err != nil || tag.RowsAffected() == 0 {
		return err
	}
	return ingest.Notify(ctx, tx, user)
}
