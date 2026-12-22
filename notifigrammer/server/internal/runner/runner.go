// Package runner keeps each source up to date: scheduled sync, webhook nudges and live streams.
package runner

import (
	"context"
	"errors"
	"fmt"
	"log"
	"sync"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/daypick/notifigrammer/internal/connector"
	"github.com/daypick/notifigrammer/internal/ingest"
)

const (
	maxBackoff  = 30 * time.Minute
	syncTimeout = 2 * time.Minute
	pollEvery   = 500 * time.Millisecond
)

type Runner struct {
	pool     *pgxpool.Pool
	in       *ingest.Ingester
	interval time.Duration
}

func New(pool *pgxpool.Pool, in *ingest.Ingester, interval time.Duration) *Runner {
	return &Runner{pool, in, interval}
}

// Run serves one source until ctx ends. An advisory lock lets only one server at a time do so;
// the others wait to take over.
func (r *Runner) Run(ctx context.Context, c connector.Connector) {
	for ctx.Err() == nil {
		if err := r.lead(ctx, c); err != nil && ctx.Err() == nil {
			log.Printf("%s: %v", c.Source(), err)
		}
		sleep(ctx, 5*time.Second)
	}
}

func (r *Runner) lead(ctx context.Context, c connector.Connector) error {
	conn, err := r.pool.Acquire(ctx)
	if err != nil {
		return err
	}
	defer conn.Release()
	// Advisory locks cover the whole database, so the key names the schema too.
	var key int64
	if err := conn.QueryRow(ctx, "SELECT hashtextextended('notifigrammer:' || $1 || ':' || current_schema(), 0)", c.Source()).Scan(&key); err != nil {
		return err
	}
	var locked bool
	if err := conn.QueryRow(ctx, "SELECT pg_try_advisory_lock($1)", key).Scan(&locked); err != nil || !locked {
		return err
	}
	defer func() {
		// Without this a returned connection would keep the lock.
		unlock, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()
		if _, err := conn.Exec(unlock, "SELECT pg_advisory_unlock($1)", key); err != nil {
			conn.Conn().Close(unlock)
		}
	}()

	if err := r.addScopes(ctx, c); err != nil {
		return err
	}
	// Webhooks and live events were missed while nobody was leading.
	if err := r.Nudge(ctx, c.Source()); err != nil {
		return err
	}
	ctx, cancel := context.WithCancel(ctx)
	var wg sync.WaitGroup
	defer wg.Wait()
	defer cancel()
	if s, ok := c.(connector.Streamer); ok {
		wg.Go(func() {
			err := s.Run(ctx, func(ctx context.Context, e connector.Event) error {
				return pgx.BeginFunc(ctx, r.pool, func(tx pgx.Tx) error {
					_, err := r.in.Ingest(ctx, tx, c.Source(), ingest.ViaStream, []connector.Event{e})
					return err
				})
			})
			if ctx.Err() == nil {
				log.Printf("%s: luồng trực tiếp dừng hẳn, chỉ còn sync định kỳ: %v", c.Source(), err)
			}
		})
	}
	checked := time.Now()
	for ctx.Err() == nil {
		if time.Since(checked) > 10*time.Second {
			// The lock lives and dies with this connection.
			if err := conn.Ping(ctx); err != nil {
				return fmt.Errorf("mất khóa: %w", err)
			}
			checked = time.Now()
		}
		ran, err := r.syncDue(ctx, c)
		if err != nil {
			return err
		}
		if !ran {
			sleep(ctx, pollEvery)
		}
	}
	return nil
}

func (r *Runner) addScopes(ctx context.Context, c connector.Connector) error {
	for _, scope := range c.Scopes() {
		if _, err := r.pool.Exec(ctx, "INSERT INTO sync_cursors (source_type, scope, cursor) VALUES ($1, $2, $3) ON CONFLICT DO NOTHING",
			c.Source(), scope, c.Start(time.Now())); err != nil {
			return err
		}
	}
	return nil
}

// syncDue syncs the scope that has been due longest, if any. A source's own failure is recorded
// on the scope and delays only that scope; the returned error is a database failure.
func (r *Runner) syncDue(ctx context.Context, c connector.Connector) (bool, error) {
	var req connector.Request
	var started time.Time
	err := r.pool.QueryRow(ctx, `SELECT scope, cursor, clock_timestamp() FROM sync_cursors
		WHERE source_type = $1 AND scope = ANY($2) AND next_run_at <= now() ORDER BY next_run_at LIMIT 1`,
		c.Source(), c.Scopes()).Scan(&req.Scope, &req.Cursor, &started)
	if errors.Is(err, pgx.ErrNoRows) {
		return false, nil
	} else if err != nil {
		return false, err
	}

	syncCtx, cancel := context.WithTimeout(ctx, syncTimeout)
	defer cancel()
	events, next, syncErr := c.Sync(syncCtx, req)
	if ctx.Err() != nil {
		return false, nil
	}
	if syncErr != nil {
		log.Printf("%s/%s: sync lỗi: %v", c.Source(), req.Scope, syncErr)
		_, err := r.pool.Exec(ctx, `UPDATE sync_cursors SET last_status = 'failed', last_error = left($3, 300),
			failures = failures + 1, updated_at = now(),
			next_run_at = now() + LEAST($4::float8 * power(2, LEAST(failures, 10)), $5::float8) * interval '1 second'
			WHERE source_type = $1 AND scope = $2`,
			c.Source(), req.Scope, syncErr.Error(), r.interval.Seconds(), maxBackoff.Seconds())
		return true, err
	}
	return true, pgx.BeginFunc(ctx, r.pool, func(tx pgx.Tx) error {
		if _, err := r.in.Ingest(ctx, tx, c.Source(), ingest.ViaSync, events); err != nil {
			return err
		}
		// A nudge that arrived during the sync may be about something it did not see, so run again.
		tag, err := tx.Exec(ctx, `UPDATE sync_cursors SET cursor = $3, last_status = 'ok', last_error = '', failures = 0,
			updated_at = now(),
			next_run_at = now() + CASE WHEN nudged_at > $4 THEN 1 ELSE $5::float8 END * interval '1 second'
			WHERE source_type = $1 AND scope = $2`, c.Source(), req.Scope, next, started, r.interval.Seconds())
		if err == nil && tag.RowsAffected() == 0 {
			return errors.New("phạm vi đã bị gỡ trong lúc sync") // drops what was just read
		}
		return err
	})
}

// Nudge asks for a sync of every scope of a source now. A failing scope keeps its backoff, so
// webhooks cannot hammer a source that is down.
func (r *Runner) Nudge(ctx context.Context, source string) error {
	_, err := r.pool.Exec(ctx, `UPDATE sync_cursors SET nudged_at = clock_timestamp(),
		next_run_at = CASE WHEN failures = 0 THEN LEAST(next_run_at, now()) ELSE next_run_at END
		WHERE source_type = $1`, source)
	return err
}

// Clean deletes notifications older than keep, in small batches, once an hour.
func (r *Runner) Clean(ctx context.Context, keep time.Duration) {
	const batch = 5000
	for ctx.Err() == nil {
		for {
			n, err := r.deleteOlder(ctx, keep, batch)
			if err != nil && ctx.Err() == nil {
				log.Printf("dọn dữ liệu: %v", err)
			}
			if err != nil || n < batch {
				break
			}
		}
		if _, err := r.pool.Exec(ctx, "DELETE FROM access_tokens WHERE expires_at < now()"); err != nil && ctx.Err() == nil {
			log.Printf("dọn token: %v", err)
		}
		sleep(ctx, time.Hour)
	}
}

func (r *Runner) deleteOlder(ctx context.Context, keep time.Duration, batch int) (int64, error) {
	tag, err := r.pool.Exec(ctx, `DELETE FROM notifications WHERE id IN (
		SELECT id FROM notifications WHERE created_at < now() - $1::float8 * interval '1 second' ORDER BY created_at LIMIT $2)`,
		keep.Seconds(), batch)
	return tag.RowsAffected(), err
}

// Status describes one scope for the command line.
type Status struct {
	Source, Scope, Last, Error string
	Failures                   int
	Next                       time.Time
}

func (r *Runner) Status(ctx context.Context) ([]Status, error) {
	rows, err := r.pool.Query(ctx, "SELECT source_type, scope, last_status, last_error, failures, next_run_at FROM sync_cursors ORDER BY 1, 2")
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, pgx.RowToStructByPos[Status])
}

func sleep(ctx context.Context, d time.Duration) {
	select {
	case <-ctx.Done():
	case <-time.After(d):
	}
}
