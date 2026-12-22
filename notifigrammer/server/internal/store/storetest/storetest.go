// Package storetest gives integration tests an empty, migrated database schema.
package storetest

import (
	"context"
	"os"
	"testing"

	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/daypick/notifigrammer/internal/store"
)

// Fresh returns a pool whose search path is schema, recreated empty and migrated. It skips the
// test when NOTIFI_TEST_DATABASE_URL is not set. Each test package uses its own schema so packages
// can run in parallel against the same database.
func Fresh(t *testing.T, schema string) *pgxpool.Pool {
	t.Helper()
	url := os.Getenv("NOTIFI_TEST_DATABASE_URL")
	if url == "" {
		t.Skip("NOTIFI_TEST_DATABASE_URL chưa đặt; bỏ qua kiểm thử tích hợp")
	}
	ctx := context.Background()
	admin, err := store.Open(ctx, url, "")
	if err != nil {
		t.Fatal(err)
	}
	if _, err := admin.Exec(ctx, "DROP SCHEMA IF EXISTS "+schema+" CASCADE; CREATE SCHEMA "+schema); err != nil {
		admin.Close()
		t.Fatal(err)
	}
	admin.Close()
	pool, err := store.Open(ctx, url, schema)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(pool.Close)
	if _, err := store.Migrate(ctx, pool); err != nil {
		t.Fatal(err)
	}
	return pool
}
