-- Tenavix EA event ingestion.
-- Safe additive migration. Does not modify existing account data.

CREATE TABLE IF NOT EXISTS ea_trade_events (
    id                 UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    trading_account_id UUID NOT NULL REFERENCES trading_accounts(id) ON DELETE CASCADE,
    bot_license_id     UUID NOT NULL REFERENCES bot_licenses(id) ON DELETE CASCADE,
    ea_instance_id     VARCHAR(128) NOT NULL,
    idempotency_key    VARCHAR(128) NOT NULL,
    event_type         VARCHAR(64) NOT NULL,
    payload            JSONB NOT NULL DEFAULT '{}'::jsonb,
    created_at         TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    CONSTRAINT uq_ea_trade_event_license_key
        UNIQUE (bot_license_id, idempotency_key)
);

CREATE INDEX IF NOT EXISTS idx_ea_trade_events_account_created
    ON ea_trade_events(trading_account_id, created_at DESC);
