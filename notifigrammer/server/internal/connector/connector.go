// Package connector defines what a notification source provides.
package connector

import (
	"context"
	"encoding/json"
	"time"
)

// Event is something that happened in a source. It never carries titles or message text.
type Event struct {
	ExternalID   string // the same whether the event arrives by stream or by sync
	Type         string // the verb: "assigned", "mentioned", …
	SubjectID    string
	SubjectLabel string
	ObjectLabel  string            // short identifier such as "Bug #1234"
	ContextLabel string            // project or channel name
	Target       map[string]string // what a client needs to open the original
	GroupOn      string            // events of one type on the same thing and day are merged
	Recipients   []string          // account ids in the source
	OccurredAt   time.Time
}

// Request is one sync of one scope.
type Request struct {
	Scope  string
	Cursor json.RawMessage
}

// Connector reads a source. Every source must support sync; it is what makes delivery reliable.
type Connector interface {
	Source() string
	// Scopes are the parts of the source that are synced separately.
	Scopes() []string
	// Start is the cursor of a scope that has never been synced.
	Start(now time.Time) json.RawMessage
	// Sync returns what happened since the cursor, and the next cursor. Returning events again is
	// harmless.
	Sync(ctx context.Context, req Request) ([]Event, json.RawMessage, error)
}

// Streamer is a connector that also holds a live connection to its source.
type Streamer interface {
	// Run blocks until ctx ends or the connection can never succeed. Events that emit fails to
	// store are picked up by the next sync.
	Run(ctx context.Context, emit func(context.Context, Event) error) error
}
