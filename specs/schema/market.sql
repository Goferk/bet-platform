-- Market database: official market state, independent from the bet shards.

CREATE TYPE market_status AS ENUM ('open', 'closed', 'resolved', 'releasing', 'released');
CREATE TYPE result_decision AS ENUM ('applied', 'duplicate', 'older', 'conflict', 'late');

CREATE TABLE markets (
  id              uuid PRIMARY KEY,
  provider        text NOT NULL,
  provider_ref    text NOT NULL,
  status          market_status NOT NULL DEFAULT 'open',
  close_time      timestamptz NOT NULL,
  hold_seconds    integer NOT NULL DEFAULT 43200 CHECK (hold_seconds >= 0),  -- 12 h; used when creating holds
  first_result_at timestamptz,
  result_version  bigint,
  revision        bigint NOT NULL DEFAULT 0,           -- +1 per market event, orders them
  created_at      timestamptz NOT NULL,
  UNIQUE (provider, provider_ref)
);

CREATE TABLE selections (
  id           uuid PRIMARY KEY,
  market_id    uuid NOT NULL REFERENCES markets (id),
  provider_ref text NOT NULL,
  UNIQUE (market_id, provider_ref)
);

-- Every delivery is kept, including the ones we ignore.
CREATE TABLE market_results (
  id          uuid PRIMARY KEY,
  market_id   uuid NOT NULL REFERENCES markets (id),
  version     bigint NOT NULL,                   -- sent by the provider; higher is newer
  outcomes    jsonb NOT NULL,
  resolved_at timestamptz,                       -- only used as a close time
  received_at timestamptz NOT NULL,
  decision    result_decision NOT NULL
);
CREATE UNIQUE INDEX one_applied_result_per_version
  ON market_results (market_id, version) WHERE decision = 'applied';
CREATE INDEX results_by_market ON market_results (market_id, received_at);

-- Admin changes to close time or hold length.
CREATE TABLE market_changes (
  id         uuid PRIMARY KEY,
  market_id  uuid NOT NULL REFERENCES markets (id),
  field      text NOT NULL CHECK (field IN ('close_time', 'hold_seconds')),
  old_value  text,
  new_value  text NOT NULL,
  changed_by text NOT NULL,
  approved_by text NOT NULL,
  reason     text NOT NULL,
  changed_at timestamptz NOT NULL,
  CHECK (approved_by <> changed_by)
);

-- Lets close, settlement and release resume per shard after a crash.
CREATE TABLE market_shard_progress (
  market_id       uuid NOT NULL REFERENCES markets (id),
  shard           smallint NOT NULL,
  closed_at       timestamptz,
  scanned_at      timestamptz,
  settled_version bigint,
  released_at     timestamptz,
  PRIMARY KEY (market_id, shard)
);

-- Same role as the bet shard outbox. Rows are inserted while holding the
-- market row lock, so id order equals commit order within one market.
CREATE TABLE outbox (
  id           bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  event_id     uuid NOT NULL,
  topic        text NOT NULL,
  message_key  text NOT NULL,
  payload      bytea NOT NULL,
  created_at   timestamptz NOT NULL DEFAULT now(),
  published_at timestamptz
);
CREATE INDEX outbox_pending ON outbox (id) WHERE published_at IS NULL;
