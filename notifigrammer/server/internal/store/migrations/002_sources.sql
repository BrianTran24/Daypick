-- Administrators set up sources from the app.
ALTER TABLE users ADD COLUMN is_admin BOOLEAN NOT NULL DEFAULT false;

-- One connection per kind of source. secret is encrypted with a key kept outside the database.
-- Every change takes a new revision, which restarts the connector.
CREATE SEQUENCE source_revisions;
CREATE TABLE sources (
    source_type TEXT PRIMARY KEY CHECK (source_type IN ('zentao', 'discord')),
    settings    JSONB NOT NULL,
    secret      BYTEA NOT NULL,
    revision    BIGINT NOT NULL DEFAULT nextval('source_revisions'),
    updated_by  BIGINT REFERENCES users (id) ON DELETE SET NULL,
    updated_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- The name a person sees for the account they linked.
ALTER TABLE source_identities ADD COLUMN label TEXT NOT NULL DEFAULT '';
