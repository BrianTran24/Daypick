// Package service holds the TMS workflows on top of PostgreSQL: users and sessions, strings and
// their versions, constraints, reviews, releases and ARB import and export. The web interface and
// the command line both go through it, so every rule is enforced in one place.
package service

import (
	"context"
	"errors"
	"fmt"
	"strings"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/daypick/tms/internal/tms"
)

// Service runs the TMS workflows.
type Service struct {
	db  *pgxpool.Pool
	now func() time.Time
}

func New(db *pgxpool.Pool) *Service { return &Service{db: db, now: time.Now} }

// Error is a refusal meant for the user, written in Vietnamese.
type Error struct{ Message string }

func (e *Error) Error() string { return e.Message }

func fail(format string, args ...any) error { return &Error{Message: fmt.Sprintf(format, args...)} }

// ValidationError lists the rules a text breaks.
type ValidationError struct{ Violations []tms.Violation }

func (e *ValidationError) Error() string {
	msgs := make([]string, len(e.Violations))
	for i, v := range e.Violations {
		msgs[i] = v.Message
	}
	return strings.Join(msgs, " ")
}

var (
	ErrForbidden = errors.New("Bạn không có quyền làm việc này.")
	ErrNotFound  = errors.New("không tìm thấy")
)

func notFound(err error) error {
	if errors.Is(err, pgx.ErrNoRows) {
		return ErrNotFound
	}
	return err
}

func isUnique(err error) bool {
	var pe *pgconn.PgError
	return errors.As(err, &pe) && pe.Code == "23505"
}

// querier is a pool or a transaction.
type querier interface {
	Exec(ctx context.Context, sql string, args ...any) (pgconn.CommandTag, error)
	Query(ctx context.Context, sql string, args ...any) (pgx.Rows, error)
	QueryRow(ctx context.Context, sql string, args ...any) pgx.Row
}

func (s *Service) tx(ctx context.Context, fn func(tx pgx.Tx) error) error {
	return pgx.BeginFunc(ctx, s.db, fn)
}

// actorName is how a user appears in history; imports run without a user are "hệ thống".
func actorName(u *tms.User) string {
	if u == nil {
		return "hệ thống"
	}
	if u.Name != "" {
		return u.Name
	}
	return u.Email
}

func audit(ctx context.Context, q querier, projectID int64, u *tms.User, action, details string) error {
	var pid any
	if projectID != 0 {
		pid = projectID
	}
	_, err := q.Exec(ctx, "INSERT INTO audit_log (project_id, user_name, action, details) VALUES ($1, $2, $3, $4)",
		pid, actorName(u), action, details)
	return err
}

func requireOperator(u tms.User) error {
	if !u.Role.CanOperate() {
		return ErrForbidden
	}
	return nil
}

func requireAdmin(u tms.User) error {
	if u.Role != tms.RoleAdmin {
		return ErrForbidden
	}
	return nil
}

// normalize turns browser line endings into \n, so character and line counts match what is stored.
func normalize(text string) string {
	return strings.ReplaceAll(strings.ReplaceAll(text, "\r\n", "\n"), "\r", "\n")
}
