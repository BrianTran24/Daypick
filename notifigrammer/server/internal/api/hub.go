package api

import (
	"context"
	"log"
	"strconv"
	"sync"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/daypick/notifigrammer/internal/ingest"
)

// Hub passes PostgreSQL notifications to the open streams of the person they are for.
type Hub struct {
	mu      sync.Mutex
	streams map[chan struct{}]int64
}

func NewHub() *Hub { return &Hub{streams: map[chan struct{}]int64{}} }

// Listen runs until ctx ends, reconnecting as needed.
func (h *Hub) Listen(ctx context.Context, pool *pgxpool.Pool) {
	for ctx.Err() == nil {
		if err := h.listen(ctx, pool); err != nil && ctx.Err() == nil {
			log.Printf("LISTEN: %v", err)
		}
		select {
		case <-ctx.Done():
		case <-time.After(time.Second):
		}
	}
}

func (h *Hub) listen(ctx context.Context, pool *pgxpool.Pool) error {
	pooled, err := pool.Acquire(ctx)
	if err != nil {
		return err
	}
	conn := pooled.Hijack() // a listening connection must not go back to the pool
	defer conn.Close(context.Background())
	if _, err := conn.Exec(ctx, "LISTEN "+ingest.Channel); err != nil {
		return err
	}
	h.wake(0) // something may have changed while nobody was listening
	for {
		n, err := conn.WaitForNotification(ctx)
		if err != nil {
			return err
		}
		if user, err := strconv.ParseInt(n.Payload, 10, 64); err == nil {
			h.wake(user)
		}
	}
}

// wake signals one person's streams, or everyone's for user 0.
func (h *Hub) wake(user int64) {
	h.mu.Lock()
	defer h.mu.Unlock()
	for ch, owner := range h.streams {
		if user != 0 && owner != user {
			continue
		}
		select {
		case ch <- struct{}{}:
		default: // a wake-up is already waiting
		}
	}
}

func (h *Hub) subscribe(user int64) (<-chan struct{}, func()) {
	ch := make(chan struct{}, 1)
	h.mu.Lock()
	defer h.mu.Unlock()
	h.streams[ch] = user
	return ch, func() {
		h.mu.Lock()
		defer h.mu.Unlock()
		delete(h.streams, ch)
	}
}
