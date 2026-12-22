// Package tms holds the translation rules: roles, statuses, placeholders and constraints. It has no
// dependency on the database or the web.
package tms

import "time"

// Role decides what a user may do.
type Role string

const (
	RoleAdmin      Role = "admin"      // everything, including users
	RoleOperator   Role = "operator"   // sources, constraints, reviews, releases
	RoleTranslator Role = "translator" // translate the languages assigned to them
)

func (r Role) Valid() bool { return r == RoleAdmin || r == RoleOperator || r == RoleTranslator }

// CanOperate reports whether the role may manage sources, constraints, reviews and releases.
func (r Role) CanOperate() bool { return r == RoleAdmin || r == RoleOperator }

// Status of one translation version.
type Status string

const (
	StatusPending  Status = "pending"  // waiting for review
	StatusApproved Status = "approved" // may be distributed
	StatusRejected Status = "rejected" // sent back to the translator
)

type User struct {
	ID        int64
	Email     string
	Name      string
	Role      Role
	Active    bool
	Locales   []string // languages a translator may edit
	CreatedAt time.Time
}

// CanTranslate reports whether the user may edit translations in locale.
func (u User) CanTranslate(locale string) bool {
	if u.Role.CanOperate() {
		return true
	}
	for _, l := range u.Locales {
		if l == locale {
			return true
		}
	}
	return false
}

type Project struct {
	ID           int64
	Slug         string
	Name         string
	SourceLocale string
}

type Locale struct {
	Code    string
	Name    string
	Enabled bool
}

// Key is one translatable string, with its current source text.
type Key struct {
	ID            int64
	Key           string
	Description   string
	Placeholders  []string
	SourceVersion int
	SourceText    string
	Archived      bool
	UpdatedAt     time.Time
}

// TranslationVersion is one saved text of a key in a locale. Every save creates the next version.
type TranslationVersion struct {
	ID            int64
	KeyID         int64
	Locale        string
	Version       int
	Text          string
	SourceVersion int // the source version this text translates
	Status        Status
	CreatedBy     string
	CreatedAt     time.Time
	ReviewedBy    string
	ReviewedAt    *time.Time
	ReviewNote    string
	Releases      []string // app versions this text was distributed in
}

// Outdated reports whether the source changed since this text was written.
func (t TranslationVersion) Outdated(current int) bool { return t.SourceVersion < current }

type SourceVersion struct {
	ID        int64
	Version   int
	Text      string
	CreatedBy string
	CreatedAt time.Time
	Releases  []string
}

type Release struct {
	ID            int64
	AppVersion    string
	Notes         string
	Distributed   bool
	CreatedBy     string
	CreatedAt     time.Time
	DistributedBy string
	DistributedAt *time.Time
}

type AuditEntry struct {
	At      time.Time
	User    string
	Action  string
	Details string
}
