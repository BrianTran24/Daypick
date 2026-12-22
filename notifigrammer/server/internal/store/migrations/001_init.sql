CREATE TABLE users (
    id           BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    auth_subject TEXT NOT NULL UNIQUE,
    display_name TEXT NOT NULL,
    locale       TEXT NOT NULL DEFAULT 'vi' CHECK (locale IN ('vi', 'en', 'zh')),
    created_at   TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- The accounts a person has in each source.
CREATE TABLE source_identities (
    source_type TEXT NOT NULL,
    external_id TEXT NOT NULL,
    user_id     BIGINT NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    PRIMARY KEY (source_type, external_id)
);
CREATE INDEX source_identities_user ON source_identities (user_id);

-- Bearer tokens issued from the command line until single sign-on is chosen.
CREATE TABLE access_tokens (
    token_hash BYTEA PRIMARY KEY,
    user_id    BIGINT NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    expires_at TIMESTAMPTZ NOT NULL
);

-- Zero-content: labels are short identifiers, never titles, message text or URLs.
CREATE TABLE notifications (
    id            BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    recipient_id  BIGINT NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    source_type   TEXT NOT NULL,
    external_id   TEXT NOT NULL CHECK (char_length(external_id) <= 128),
    event_type    TEXT NOT NULL,
    subject_id    TEXT NOT NULL,
    subject_label TEXT NOT NULL CHECK (char_length(subject_label) <= 80),
    object_label  TEXT NOT NULL DEFAULT '' CHECK (char_length(object_label) <= 64),
    context_label TEXT NOT NULL DEFAULT '' CHECK (char_length(context_label) <= 80),
    target_ref    JSONB NOT NULL CHECK (octet_length(target_ref::text) <= 256),
    group_key     TEXT NOT NULL CHECK (char_length(group_key) <= 200),
    ingested_via  TEXT NOT NULL CHECK (ingested_via IN ('webhook', 'stream', 'sync')),
    occurred_at   TIMESTAMPTZ NOT NULL,
    created_at    TIMESTAMPTZ NOT NULL DEFAULT now(),
    read_at       TIMESTAMPTZ,
    UNIQUE (source_type, recipient_id, external_id)
);
CREATE INDEX notifications_feed ON notifications (recipient_id, group_key, id DESC);
CREATE INDEX notifications_retention ON notifications (created_at);

-- form is chosen by the number of distinct people in a group: 1, 2, or 3 and more.
CREATE TABLE notification_templates (
    source_type TEXT NOT NULL,
    event_type  TEXT NOT NULL,
    locale      TEXT NOT NULL CHECK (locale IN ('vi', 'en', 'zh')),
    form        TEXT NOT NULL CHECK (form IN ('one', 'two', 'many')),
    body        TEXT NOT NULL,
    PRIMARY KEY (source_type, event_type, locale, form)
);

-- nudged_at is set by a webhook: sync soon.
CREATE TABLE sync_cursors (
    source_type TEXT NOT NULL,
    scope       TEXT NOT NULL,
    cursor      JSONB NOT NULL,
    nudged_at   TIMESTAMPTZ,
    last_status TEXT NOT NULL DEFAULT 'ok' CHECK (last_status IN ('ok', 'failed')),
    last_error  TEXT NOT NULL DEFAULT '',
    failures    INT NOT NULL DEFAULT 0,
    next_run_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
    PRIMARY KEY (source_type, scope)
);

INSERT INTO notification_templates (source_type, event_type, locale, form, body) VALUES
('*', '*', 'vi', 'one',  '{subject} có cập nhật trong {context}'),
('*', '*', 'vi', 'two',  '{subject} và {subject2} có cập nhật trong {context}'),
('*', '*', 'vi', 'many', '{subject} và {others} người khác có cập nhật trong {context}'),
('*', '*', 'en', 'one',  '{subject} posted an update in {context}'),
('*', '*', 'en', 'two',  '{subject} and {subject2} posted updates in {context}'),
('*', '*', 'en', 'many', '{subject} and {others} others posted updates in {context}'),
('*', '*', 'zh', 'one',  '{subject} 在 {context} 有更新'),
('*', '*', 'zh', 'two',  '{subject} 和 {subject2} 在 {context} 有更新'),
('*', '*', 'zh', 'many', '{subject} 等 {total} 人在 {context} 有更新'),

('zentao', 'assigned', 'vi', 'one',  '{subject} đã giao {object} cho bạn trong {context}'),
('zentao', 'assigned', 'vi', 'two',  '{subject} và {subject2} đã giao {object} cho bạn trong {context}'),
('zentao', 'assigned', 'vi', 'many', '{subject} và {others} người khác đã giao {object} cho bạn trong {context}'),
('zentao', 'assigned', 'en', 'one',  '{subject} assigned {object} to you in {context}'),
('zentao', 'assigned', 'en', 'two',  '{subject} and {subject2} assigned {object} to you in {context}'),
('zentao', 'assigned', 'en', 'many', '{subject} and {others} others assigned {object} to you in {context}'),
('zentao', 'assigned', 'zh', 'one',  '{subject} 在 {context} 将 {object} 指派给你'),
('zentao', 'assigned', 'zh', 'two',  '{subject} 和 {subject2} 在 {context} 将 {object} 指派给你'),
('zentao', 'assigned', 'zh', 'many', '{subject} 等 {total} 人在 {context} 将 {object} 指派给你'),

('zentao', 'commented', 'vi', 'one',  '{subject} đã bình luận về {object} trong {context}'),
('zentao', 'commented', 'vi', 'two',  '{subject} và {subject2} đã bình luận về {object} trong {context}'),
('zentao', 'commented', 'vi', 'many', '{subject} và {others} người khác đã bình luận về {object} trong {context}'),
('zentao', 'commented', 'en', 'one',  '{subject} commented on {object} in {context}'),
('zentao', 'commented', 'en', 'two',  '{subject} and {subject2} commented on {object} in {context}'),
('zentao', 'commented', 'en', 'many', '{subject} and {others} others commented on {object} in {context}'),
('zentao', 'commented', 'zh', 'one',  '{subject} 在 {context} 评论了 {object}'),
('zentao', 'commented', 'zh', 'two',  '{subject} 和 {subject2} 在 {context} 评论了 {object}'),
('zentao', 'commented', 'zh', 'many', '{subject} 等 {total} 人在 {context} 评论了 {object}'),

('zentao', 'resolved', 'vi', 'one',  '{subject} đã xử lý {object} trong {context}'),
('zentao', 'resolved', 'vi', 'two',  '{subject} và {subject2} đã xử lý {object} trong {context}'),
('zentao', 'resolved', 'vi', 'many', '{subject} và {others} người khác đã xử lý {object} trong {context}'),
('zentao', 'resolved', 'en', 'one',  '{subject} resolved {object} in {context}'),
('zentao', 'resolved', 'en', 'two',  '{subject} and {subject2} resolved {object} in {context}'),
('zentao', 'resolved', 'en', 'many', '{subject} and {others} others resolved {object} in {context}'),
('zentao', 'resolved', 'zh', 'one',  '{subject} 在 {context} 解决了 {object}'),
('zentao', 'resolved', 'zh', 'two',  '{subject} 和 {subject2} 在 {context} 解决了 {object}'),
('zentao', 'resolved', 'zh', 'many', '{subject} 等 {total} 人在 {context} 解决了 {object}'),

('zentao', 'reopened', 'vi', 'one',  '{subject} đã mở lại {object} trong {context}'),
('zentao', 'reopened', 'vi', 'two',  '{subject} và {subject2} đã mở lại {object} trong {context}'),
('zentao', 'reopened', 'vi', 'many', '{subject} và {others} người khác đã mở lại {object} trong {context}'),
('zentao', 'reopened', 'en', 'one',  '{subject} reopened {object} in {context}'),
('zentao', 'reopened', 'en', 'two',  '{subject} and {subject2} reopened {object} in {context}'),
('zentao', 'reopened', 'en', 'many', '{subject} and {others} others reopened {object} in {context}'),
('zentao', 'reopened', 'zh', 'one',  '{subject} 在 {context} 重新激活了 {object}'),
('zentao', 'reopened', 'zh', 'two',  '{subject} 和 {subject2} 在 {context} 重新激活了 {object}'),
('zentao', 'reopened', 'zh', 'many', '{subject} 等 {total} 人在 {context} 重新激活了 {object}'),

('zentao', 'closed', 'vi', 'one',  '{subject} đã đóng {object} trong {context}'),
('zentao', 'closed', 'vi', 'two',  '{subject} và {subject2} đã đóng {object} trong {context}'),
('zentao', 'closed', 'vi', 'many', '{subject} và {others} người khác đã đóng {object} trong {context}'),
('zentao', 'closed', 'en', 'one',  '{subject} closed {object} in {context}'),
('zentao', 'closed', 'en', 'two',  '{subject} and {subject2} closed {object} in {context}'),
('zentao', 'closed', 'en', 'many', '{subject} and {others} others closed {object} in {context}'),
('zentao', 'closed', 'zh', 'one',  '{subject} 在 {context} 关闭了 {object}'),
('zentao', 'closed', 'zh', 'two',  '{subject} 和 {subject2} 在 {context} 关闭了 {object}'),
('zentao', 'closed', 'zh', 'many', '{subject} 等 {total} 人在 {context} 关闭了 {object}'),

('discord', 'mentioned', 'vi', 'one',  '{subject} đã nhắc đến bạn trong {context}'),
('discord', 'mentioned', 'vi', 'two',  '{subject} và {subject2} đã nhắc đến bạn trong {context}'),
('discord', 'mentioned', 'vi', 'many', '{subject} và {others} người khác đã nhắc đến bạn trong {context}'),
('discord', 'mentioned', 'en', 'one',  '{subject} mentioned you in {context}'),
('discord', 'mentioned', 'en', 'two',  '{subject} and {subject2} mentioned you in {context}'),
('discord', 'mentioned', 'en', 'many', '{subject} and {others} others mentioned you in {context}'),
('discord', 'mentioned', 'zh', 'one',  '{subject} 在 {context} 提到了你'),
('discord', 'mentioned', 'zh', 'two',  '{subject} 和 {subject2} 在 {context} 提到了你'),
('discord', 'mentioned', 'zh', 'many', '{subject} 等 {total} 人在 {context} 提到了你'),

('discord', 'replied', 'vi', 'one',  '{subject} đã trả lời bạn trong {context}'),
('discord', 'replied', 'vi', 'two',  '{subject} và {subject2} đã trả lời bạn trong {context}'),
('discord', 'replied', 'vi', 'many', '{subject} và {others} người khác đã trả lời bạn trong {context}'),
('discord', 'replied', 'en', 'one',  '{subject} replied to you in {context}'),
('discord', 'replied', 'en', 'two',  '{subject} and {subject2} replied to you in {context}'),
('discord', 'replied', 'en', 'many', '{subject} and {others} others replied to you in {context}'),
('discord', 'replied', 'zh', 'one',  '{subject} 在 {context} 回复了你'),
('discord', 'replied', 'zh', 'two',  '{subject} 和 {subject2} 在 {context} 回复了你'),
('discord', 'replied', 'zh', 'many', '{subject} 等 {total} 人在 {context} 回复了你');
