CREATE TABLE users (
    id            BIGSERIAL PRIMARY KEY,
    email         TEXT NOT NULL UNIQUE,
    name          TEXT NOT NULL,
    password_hash TEXT NOT NULL,
    role          TEXT NOT NULL CHECK (role IN ('admin', 'operator', 'translator')),
    active        BOOLEAN NOT NULL DEFAULT TRUE,
    created_at    TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE sessions (
    token_hash BYTEA PRIMARY KEY,
    user_id    BIGINT NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    csrf       TEXT NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    expires_at TIMESTAMPTZ NOT NULL
);
CREATE INDEX sessions_user ON sessions (user_id);

CREATE TABLE projects (
    id            BIGSERIAL PRIMARY KEY,
    slug          TEXT NOT NULL UNIQUE,
    name          TEXT NOT NULL,
    source_locale TEXT NOT NULL,
    created_at    TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE locales (
    project_id BIGINT NOT NULL REFERENCES projects (id) ON DELETE CASCADE,
    code       TEXT NOT NULL,
    name       TEXT NOT NULL,
    enabled    BOOLEAN NOT NULL DEFAULT TRUE,
    position   INT NOT NULL DEFAULT 0,
    PRIMARY KEY (project_id, code)
);

-- Languages a translator may edit (the same code in every project).
CREATE TABLE user_locales (
    user_id     BIGINT NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    locale_code TEXT NOT NULL,
    PRIMARY KEY (user_id, locale_code)
);

CREATE TABLE string_keys (
    id                     BIGSERIAL PRIMARY KEY,
    project_id             BIGINT NOT NULL REFERENCES projects (id) ON DELETE CASCADE,
    key                    TEXT NOT NULL,
    description            TEXT NOT NULL DEFAULT '',
    placeholders           TEXT[] NOT NULL DEFAULT '{}',
    current_source_version INT NOT NULL DEFAULT 0,
    position               INT NOT NULL DEFAULT 0,
    archived_at            TIMESTAMPTZ,
    created_at             TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at             TIMESTAMPTZ NOT NULL DEFAULT now(),
    UNIQUE (project_id, key)
);

-- Every change of a key's source text is a new version.
CREATE TABLE source_versions (
    id         BIGSERIAL PRIMARY KEY,
    key_id     BIGINT NOT NULL REFERENCES string_keys (id) ON DELETE CASCADE,
    version    INT NOT NULL,
    text       TEXT NOT NULL,
    created_by TEXT NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    UNIQUE (key_id, version)
);

-- locale_code '' applies to every locale; a locale's own row overrides it field by field.
CREATE TABLE key_constraints (
    key_id      BIGINT NOT NULL REFERENCES string_keys (id) ON DELETE CASCADE,
    locale_code TEXT NOT NULL DEFAULT '',
    min_length  INT,
    max_length  INT,
    max_lines   INT,
    pattern     TEXT,
    updated_by  TEXT NOT NULL,
    updated_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
    PRIMARY KEY (key_id, locale_code)
);

-- Every save of a translation is the next version for its key and locale.
CREATE TABLE translation_versions (
    id             BIGSERIAL PRIMARY KEY,
    key_id         BIGINT NOT NULL REFERENCES string_keys (id) ON DELETE CASCADE,
    locale_code    TEXT NOT NULL,
    version        INT NOT NULL,
    text           TEXT NOT NULL,
    source_version INT NOT NULL,
    status         TEXT NOT NULL CHECK (status IN ('pending', 'approved', 'rejected')),
    created_by     TEXT NOT NULL,
    created_at     TIMESTAMPTZ NOT NULL DEFAULT now(),
    reviewed_by    TEXT NOT NULL DEFAULT '',
    reviewed_at    TIMESTAMPTZ,
    review_note    TEXT NOT NULL DEFAULT '',
    UNIQUE (key_id, locale_code, version)
);
CREATE INDEX translation_versions_latest ON translation_versions (key_id, locale_code, version DESC);

CREATE TABLE releases (
    id             BIGSERIAL PRIMARY KEY,
    project_id     BIGINT NOT NULL REFERENCES projects (id) ON DELETE CASCADE,
    app_version    TEXT NOT NULL,
    notes          TEXT NOT NULL DEFAULT '',
    created_by     TEXT NOT NULL,
    created_at     TIMESTAMPTZ NOT NULL DEFAULT now(),
    distributed_at TIMESTAMPTZ,
    distributed_by TEXT NOT NULL DEFAULT '',
    UNIQUE (project_id, app_version)
);

-- What a distributed release shipped: the source version and, per locale, the translation version
-- (NULL when the app falls back to the source text).
CREATE TABLE release_items (
    release_id             BIGINT NOT NULL REFERENCES releases (id) ON DELETE CASCADE,
    key_id                 BIGINT NOT NULL REFERENCES string_keys (id) ON DELETE CASCADE,
    locale_code            TEXT NOT NULL,
    source_version_id      BIGINT NOT NULL REFERENCES source_versions (id),
    translation_version_id BIGINT REFERENCES translation_versions (id),
    PRIMARY KEY (release_id, key_id, locale_code)
);
CREATE INDEX release_items_source ON release_items (source_version_id);
CREATE INDEX release_items_translation ON release_items (translation_version_id);

CREATE TABLE audit_log (
    id         BIGSERIAL PRIMARY KEY,
    project_id BIGINT REFERENCES projects (id) ON DELETE CASCADE,
    at         TIMESTAMPTZ NOT NULL DEFAULT now(),
    user_name  TEXT NOT NULL,
    action     TEXT NOT NULL,
    details    TEXT NOT NULL
);
CREATE INDEX audit_log_project ON audit_log (project_id, at DESC);
