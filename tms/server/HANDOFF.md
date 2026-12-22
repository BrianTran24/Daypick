# TMS Go server: status

Complete as of 2026-12-21. Builds with Go 1.27, `go vet` is clean and `go test ./...` passes against
PostgreSQL 16 (set `TMS_TEST_DATABASE_URL`). See README.md (Vietnamese) for running it.

Design notes:
- Versions: `source_versions` per key, `translation_versions` per key + locale, both numbered under a
  row lock on `string_keys`. Saving identical text creates no version.
- `release_items` freeze, per distributed release, the source version of every key (row with the
  source locale) and the latest approved translation per target locale (NULL = source fallback).
  "Distributed in" lists come from joining these rows with distributed releases.
- Distribution runs in a REPEATABLE READ transaction and is refused when an approved text breaks
  today's constraints.
- Integration tests recreate their own schema (`tms_service_test`, `tms_web_test`).
