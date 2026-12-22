-- Releases are numbered 1, 2, 3, … per project and no longer tied to one app version, so the same
-- app can receive new translations many times. Which release an app version was packaged with is
-- recorded in app_builds.
CREATE TABLE app_builds (
    id          BIGSERIAL PRIMARY KEY,
    project_id  BIGINT NOT NULL REFERENCES projects (id) ON DELETE CASCADE,
    app_version TEXT NOT NULL,
    release_id  BIGINT NOT NULL REFERENCES releases (id) ON DELETE CASCADE,
    created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
    UNIQUE (project_id, app_version)
);

INSERT INTO app_builds (project_id, app_version, release_id, created_at)
SELECT project_id, app_version, id, distributed_at FROM releases WHERE distributed_at IS NOT NULL;

-- Drafts froze no content and there are no drafts any more.
DELETE FROM releases WHERE distributed_at IS NULL;

ALTER TABLE releases ADD COLUMN number INT;
UPDATE releases r SET number = n.number
FROM (SELECT id, row_number() OVER (PARTITION BY project_id ORDER BY distributed_at, id) AS number FROM releases) n
WHERE n.id = r.id;
ALTER TABLE releases ALTER COLUMN number SET NOT NULL;
ALTER TABLE releases ADD UNIQUE (project_id, number);
ALTER TABLE releases DROP COLUMN app_version;
ALTER TABLE releases DROP COLUMN created_at;
ALTER TABLE releases DROP COLUMN created_by;
ALTER TABLE releases RENAME COLUMN distributed_at TO published_at;
ALTER TABLE releases RENAME COLUMN distributed_by TO published_by;
ALTER TABLE releases ALTER COLUMN published_at SET DEFAULT now();
ALTER TABLE releases ALTER COLUMN published_at SET NOT NULL;

-- Whether the app may download this language.
ALTER TABLE locales ADD COLUMN downloadable BOOLEAN NOT NULL DEFAULT FALSE;
