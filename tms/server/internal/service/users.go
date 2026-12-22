package service

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"errors"
	"fmt"
	"net/mail"
	"sort"
	"strings"
	"sync"
	"time"

	"github.com/jackc/pgx/v5"
	"golang.org/x/crypto/bcrypt"

	"github.com/daypick/tms/internal/tms"
)

// SessionTTL is how long a sign-in lasts.
const SessionTTL = 14 * 24 * time.Hour

const minPassword = 8

var dummyHash = sync.OnceValue(func() []byte {
	h, _ := bcrypt.GenerateFromPassword([]byte("không phải mật khẩu"), bcrypt.DefaultCost)
	return h
})

func randomToken() string {
	b := make([]byte, 32)
	if _, err := rand.Read(b); err != nil {
		panic(err)
	}
	return base64.RawURLEncoding.EncodeToString(b)
}

func hashToken(token string) []byte {
	h := sha256.Sum256([]byte(token))
	return h[:]
}

// Login checks a password and starts a session. It returns the session token, the user and the
// session's CSRF token.
func (s *Service) Login(ctx context.Context, email, password string) (string, tms.User, string, error) {
	bad := &Error{Message: "Email hoặc mật khẩu không đúng."}
	var id int64
	var hash string
	var active bool
	err := s.db.QueryRow(ctx, "SELECT id, password_hash, active FROM users WHERE email = $1",
		strings.ToLower(strings.TrimSpace(email))).Scan(&id, &hash, &active)
	if errors.Is(err, pgx.ErrNoRows) {
		// spend the same time as a real check, so unknown emails cannot be told apart
		bcrypt.CompareHashAndPassword(dummyHash(), []byte(password))
		return "", tms.User{}, "", bad
	}
	if err != nil {
		return "", tms.User{}, "", err
	}
	if bcrypt.CompareHashAndPassword([]byte(hash), []byte(password)) != nil {
		return "", tms.User{}, "", bad
	}
	if !active {
		return "", tms.User{}, "", &Error{Message: "Tài khoản đã bị khoá."}
	}
	token, csrf := randomToken(), randomToken()
	if _, err := s.db.Exec(ctx, "DELETE FROM sessions WHERE expires_at < now()"); err != nil {
		return "", tms.User{}, "", err
	}
	if _, err := s.db.Exec(ctx, "INSERT INTO sessions (token_hash, user_id, csrf, expires_at) VALUES ($1, $2, $3, $4)",
		hashToken(token), id, csrf, s.now().Add(SessionTTL)); err != nil {
		return "", tms.User{}, "", err
	}
	u, err := s.loadUser(ctx, s.db, id)
	if err != nil {
		return "", tms.User{}, "", err
	}
	return token, u, csrf, nil
}

// Authenticate finds the active user of a session token and the session's CSRF token.
func (s *Service) Authenticate(ctx context.Context, token string) (tms.User, string, error) {
	var id int64
	var csrf string
	err := s.db.QueryRow(ctx, `SELECT s.user_id, s.csrf FROM sessions s JOIN users u ON u.id = s.user_id
		WHERE s.token_hash = $1 AND s.expires_at > now() AND u.active`, hashToken(token)).Scan(&id, &csrf)
	if err != nil {
		return tms.User{}, "", notFound(err)
	}
	u, err := s.loadUser(ctx, s.db, id)
	return u, csrf, err
}

func (s *Service) Logout(ctx context.Context, token string) error {
	_, err := s.db.Exec(ctx, "DELETE FROM sessions WHERE token_hash = $1", hashToken(token))
	return err
}

func (s *Service) loadUser(ctx context.Context, q querier, id int64) (tms.User, error) {
	var u tms.User
	err := q.QueryRow(ctx, `SELECT id, email, name, role, active, created_at,
		COALESCE((SELECT array_agg(locale_code ORDER BY locale_code) FROM user_locales WHERE user_id = users.id), '{}')
		FROM users WHERE id = $1`, id).Scan(&u.ID, &u.Email, &u.Name, &u.Role, &u.Active, &u.CreatedAt, &u.Locales)
	return u, notFound(err)
}

// HasUsers reports whether any user exists.
func (s *Service) HasUsers(ctx context.Context) (bool, error) {
	var ok bool
	err := s.db.QueryRow(ctx, "SELECT EXISTS (SELECT 1 FROM users)").Scan(&ok)
	return ok, err
}

// EnsureAdmin creates the first administrator when there are no users yet. It reports whether
// a user was created.
func (s *Service) EnsureAdmin(ctx context.Context, email, password string) (bool, error) {
	has, err := s.HasUsers(ctx)
	if err != nil || has {
		return false, err
	}
	_, err = s.createUser(ctx, nil, email, "Quản trị", password, tms.RoleAdmin, nil)
	return err == nil, err
}

func (s *Service) Users(ctx context.Context, actor tms.User) ([]tms.User, error) {
	if err := requireAdmin(actor); err != nil {
		return nil, err
	}
	rows, err := s.db.Query(ctx, "SELECT id FROM users ORDER BY active DESC, role, name")
	if err != nil {
		return nil, err
	}
	ids, err := pgx.CollectRows(rows, pgx.RowTo[int64])
	if err != nil {
		return nil, err
	}
	out := make([]tms.User, 0, len(ids))
	for _, id := range ids {
		u, err := s.loadUser(ctx, s.db, id)
		if err != nil {
			return nil, err
		}
		out = append(out, u)
	}
	return out, nil
}

func (s *Service) User(ctx context.Context, actor tms.User, id int64) (tms.User, error) {
	if err := requireAdmin(actor); err != nil {
		return tms.User{}, err
	}
	return s.loadUser(ctx, s.db, id)
}

// CreateUser adds a user. Only administrators may call it from the web.
func (s *Service) CreateUser(ctx context.Context, actor tms.User, email, name, password string, role tms.Role, locales []string) (int64, error) {
	if err := requireAdmin(actor); err != nil {
		return 0, err
	}
	return s.createUser(ctx, &actor, email, name, password, role, locales)
}

// CreateUserCLI adds a user from the command line.
func (s *Service) CreateUserCLI(ctx context.Context, email, name, password string, role tms.Role, locales []string) (int64, error) {
	return s.createUser(ctx, nil, email, name, password, role, locales)
}

func (s *Service) createUser(ctx context.Context, actor *tms.User, email, name, password string, role tms.Role, locales []string) (int64, error) {
	email = strings.ToLower(strings.TrimSpace(email))
	if a, err := mail.ParseAddress(email); err != nil || a.Address != email {
		return 0, fail("Email %q không hợp lệ.", email)
	}
	name = strings.TrimSpace(name)
	if name == "" {
		name = email
	}
	if !role.Valid() {
		return 0, fail("Vai trò không hợp lệ.")
	}
	if len(password) < minPassword {
		return 0, fail("Mật khẩu cần ít nhất %d ký tự.", minPassword)
	}
	hash, err := bcrypt.GenerateFromPassword([]byte(password), bcrypt.DefaultCost)
	if err != nil {
		return 0, err
	}
	var id int64
	err = s.tx(ctx, func(tx pgx.Tx) error {
		err := tx.QueryRow(ctx, "INSERT INTO users (email, name, password_hash, role) VALUES ($1, $2, $3, $4) RETURNING id",
			email, name, string(hash), role).Scan(&id)
		if isUnique(err) {
			return fail("Email %s đã có người dùng.", email)
		}
		if err != nil {
			return err
		}
		if err := setUserLocales(ctx, tx, id, locales); err != nil {
			return err
		}
		return audit(ctx, tx, 0, actor, "user.create", fmt.Sprintf("Tạo người dùng %s (%s)", email, role))
	})
	return id, err
}

func setUserLocales(ctx context.Context, tx pgx.Tx, id int64, locales []string) error {
	if _, err := tx.Exec(ctx, "DELETE FROM user_locales WHERE user_id = $1", id); err != nil {
		return err
	}
	seen := map[string]bool{}
	for _, l := range locales {
		l = strings.TrimSpace(l)
		if l == "" || seen[l] {
			continue
		}
		seen[l] = true
		if _, err := tx.Exec(ctx, "INSERT INTO user_locales (user_id, locale_code) VALUES ($1, $2)", id, l); err != nil {
			return err
		}
	}
	return nil
}

// UpdateUser changes a user's name, role, state and languages, and the password when one is given.
func (s *Service) UpdateUser(ctx context.Context, actor tms.User, id int64, name string, role tms.Role, active bool, locales []string, password string) error {
	if err := requireAdmin(actor); err != nil {
		return err
	}
	if !role.Valid() {
		return fail("Vai trò không hợp lệ.")
	}
	if id == actor.ID && (role != tms.RoleAdmin || !active) {
		return fail("Bạn không thể tự bỏ quyền quản trị hoặc tự khoá tài khoản của mình.")
	}
	if password != "" && len(password) < minPassword {
		return fail("Mật khẩu cần ít nhất %d ký tự.", minPassword)
	}
	return s.tx(ctx, func(tx pgx.Tx) error {
		target, err := s.loadUser(ctx, tx, id)
		if err != nil {
			return err
		}
		if strings.TrimSpace(name) == "" {
			name = target.Name
		}
		if _, err := tx.Exec(ctx, "UPDATE users SET name = $2, role = $3, active = $4 WHERE id = $1",
			id, strings.TrimSpace(name), role, active); err != nil {
			return err
		}
		if err := setUserLocales(ctx, tx, id, locales); err != nil {
			return err
		}
		if password != "" {
			hash, err := bcrypt.GenerateFromPassword([]byte(password), bcrypt.DefaultCost)
			if err != nil {
				return err
			}
			if _, err := tx.Exec(ctx, "UPDATE users SET password_hash = $2 WHERE id = $1", id, string(hash)); err != nil {
				return err
			}
		}
		if password != "" || !active {
			if _, err := tx.Exec(ctx, "DELETE FROM sessions WHERE user_id = $1", id); err != nil {
				return err
			}
		}
		sorted := append([]string(nil), locales...)
		sort.Strings(sorted)
		return audit(ctx, tx, 0, &actor, "user.update", fmt.Sprintf("Cập nhật người dùng %s: %s, %s, ngôn ngữ [%s]",
			target.Email, role, map[bool]string{true: "đang hoạt động", false: "đã khoá"}[active], strings.Join(sorted, ", ")))
	})
}

// ChangeOwnPassword checks the current password, sets a new one and ends every session of the user.
func (s *Service) ChangeOwnPassword(ctx context.Context, u tms.User, current, next string) error {
	var hash string
	if err := s.db.QueryRow(ctx, "SELECT password_hash FROM users WHERE id = $1", u.ID).Scan(&hash); err != nil {
		return notFound(err)
	}
	if bcrypt.CompareHashAndPassword([]byte(hash), []byte(current)) != nil {
		return fail("Mật khẩu hiện tại không đúng.")
	}
	if len(next) < minPassword {
		return fail("Mật khẩu cần ít nhất %d ký tự.", minPassword)
	}
	newHash, err := bcrypt.GenerateFromPassword([]byte(next), bcrypt.DefaultCost)
	if err != nil {
		return err
	}
	return s.tx(ctx, func(tx pgx.Tx) error {
		if _, err := tx.Exec(ctx, "UPDATE users SET password_hash = $2 WHERE id = $1", u.ID, string(newHash)); err != nil {
			return err
		}
		if _, err := tx.Exec(ctx, "DELETE FROM sessions WHERE user_id = $1", u.ID); err != nil {
			return err
		}
		return audit(ctx, tx, 0, &u, "user.password", "Đổi mật khẩu")
	})
}
