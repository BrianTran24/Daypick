// Package users holds people, their accounts in each source, and their access tokens.
package users

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/csv"
	"errors"
	"fmt"
	"io"
	"slices"
	"strings"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
)

var ErrNotFound = errors.New("không tìm thấy người dùng")

type User struct {
	ID          int64
	Login, Name string
	Locale      string
	Admin       bool
}

type Store struct{ pool *pgxpool.Pool }

func New(pool *pgxpool.Pool) *Store { return &Store{pool} }

var fixed = []string{"login", "name", "locale"}

// Import reads a CSV with the columns login, name and locale, then one column per source holding
// the person's account id there. It replaces the listed people's accounts and touches nobody
// else.
func (s *Store) Import(ctx context.Context, r io.Reader) (int, error) {
	in := csv.NewReader(r)
	head, err := in.Read()
	if err != nil {
		return 0, fmt.Errorf("đọc dòng tiêu đề: %w", err)
	}
	head[0] = strings.TrimPrefix(head[0], "\ufeff") // Excel writes a byte order mark
	if len(head) < len(fixed) || !slices.Equal(head[:len(fixed)], fixed) {
		return 0, fmt.Errorf("dòng tiêu đề phải bắt đầu bằng %s", strings.Join(fixed, ","))
	}
	rows, err := in.ReadAll()
	if err != nil {
		return 0, err
	}
	err = pgx.BeginFunc(ctx, s.pool, func(tx pgx.Tx) error {
		for i, row := range rows {
			for j := range row {
				row[j] = strings.TrimSpace(row[j])
			}
			if row[0] == "" || row[1] == "" {
				return fmt.Errorf("người thứ %d thiếu login hoặc name", i+1)
			}
			if row[2] == "" {
				row[2] = "vi"
			}
			var id int64
			if err := tx.QueryRow(ctx, `INSERT INTO users (auth_subject, display_name, locale) VALUES ($1, $2, $3)
				ON CONFLICT (auth_subject) DO UPDATE SET display_name = excluded.display_name, locale = excluded.locale
				RETURNING id`, row[0], row[1], row[2]).Scan(&id); err != nil {
				return fmt.Errorf("%s: %w", row[0], err)
			}
			for j, source := range head[len(fixed):] {
				if _, err := tx.Exec(ctx, "DELETE FROM source_identities WHERE user_id = $1 AND source_type = $2", id, source); err != nil {
					return err
				}
				account := row[len(fixed)+j]
				if account == "" {
					continue
				}
				if _, err := tx.Exec(ctx, "INSERT INTO source_identities (source_type, external_id, user_id) VALUES ($1, $2, $3)", source, account, id); err != nil {
					return fmt.Errorf("%s: không gắn được tài khoản %s %q (có thể đã thuộc người khác): %w", row[0], source, account, err)
				}
			}
		}
		return nil
	})
	if err != nil {
		return 0, err
	}
	return len(rows), nil
}

// Add creates a person or updates their name, language and administrator right.
func (s *Store) Add(ctx context.Context, login, name, locale string, admin bool) error {
	if login == "" || name == "" {
		return errors.New("cần login và name")
	}
	_, err := s.pool.Exec(ctx, `INSERT INTO users (auth_subject, display_name, locale, is_admin) VALUES ($1, $2, $3, $4)
		ON CONFLICT (auth_subject) DO UPDATE SET display_name = excluded.display_name, locale = excluded.locale,
		is_admin = excluded.is_admin`, login, name, locale, admin)
	return err
}

// IssueToken returns a new token for the person. Only its hash is stored.
func (s *Store) IssueToken(ctx context.Context, login string, ttl time.Duration) (string, error) {
	token := rand.Text()
	hash := sha256.Sum256([]byte(token))
	tag, err := s.pool.Exec(ctx, `INSERT INTO access_tokens (token_hash, user_id, expires_at)
		SELECT $1, id, now() + $3::float8 * interval '1 second' FROM users WHERE auth_subject = $2`, hash[:], login, ttl.Seconds())
	if err != nil {
		return "", err
	}
	if tag.RowsAffected() == 0 {
		return "", ErrNotFound
	}
	return token, nil
}

// RevokeTokens signs the person out everywhere.
func (s *Store) RevokeTokens(ctx context.Context, login string) (int64, error) {
	tag, err := s.pool.Exec(ctx, "DELETE FROM access_tokens USING users WHERE user_id = users.id AND auth_subject = $1", login)
	return tag.RowsAffected(), err
}

func (s *Store) ByToken(ctx context.Context, token string) (u User, err error) {
	hash := sha256.Sum256([]byte(token))
	err = s.pool.QueryRow(ctx, `SELECT u.id, u.auth_subject, u.display_name, u.locale, u.is_admin FROM access_tokens t JOIN users u ON u.id = t.user_id
		WHERE t.token_hash = $1 AND t.expires_at > now()`, hash[:]).Scan(&u.ID, &u.Login, &u.Name, &u.Locale, &u.Admin)
	if errors.Is(err, pgx.ErrNoRows) {
		err = ErrNotFound
	}
	return
}
