# TMS Go server: status

Complete as of 2026-12-21. Builds with Go 1.27, `go vet` is clean and `go test ./...` passes against
PostgreSQL 16 (set `TMS_TEST_DATABASE_URL`). See README.md (Vietnamese) for running it.

Design notes:
- Versions: `source_versions` per key, `translation_versions` per key + locale, both numbered under a
  row lock on `string_keys`. Saving identical text creates no version.
- `release_items` freeze, per numbered release, the source version of every key (row with the source
  locale) and the latest approved translation per target locale (NULL = source fallback).
  `app_builds` records which release an app version was packaged with.
- Publishing runs in a REPEATABLE READ transaction. It is refused when an approved text breaks
  today's constraints or when nothing changed since the last release.
- `/api/v1` serves published texts only. The manifest is signed and carries each bundle's hash.
- Integration tests recreate their own schema (`tms_service_test`, `tms_web_test`).
