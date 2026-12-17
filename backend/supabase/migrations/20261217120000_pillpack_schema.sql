-- Pillpack: medication management and personal health journal.
--
-- Isolation inside the shared FillSign project:
--   * Every Pillpack table lives in its own schema, `pillpack`. That schema is NOT exposed
--     through PostgREST, so the anon/authenticated REST endpoints cannot read it directly.
--   * Clients reach it only through `public.pillpack_*` functions. They are SECURITY INVOKER,
--     so row-level security (user_id = auth.uid()) applies to every row they touch.
--   * Composite foreign keys (medication_id, user_id) make it impossible for a row to point at
--     another person's medication even if a policy were ever loosened.
--   * Private storage bucket `pillpack-photos`; objects live under "<auth.uid()>/...".
--   * Nothing here alters existing FillSign tables, policies, auth settings or buckets.
--   * Raw Apple Health data is never stored: health_observations only accepts source = 'manual'.

create schema if not exists pillpack;
revoke all on schema pillpack from public, anon;
grant usage on schema pillpack to authenticated, service_role;

comment on schema pillpack is
  'Pillpack iOS app (medications, doses, inventory, journal). Isolated from other FillSign apps; reached via public.pillpack_* RPCs under RLS.';

-- Monotonic change counter used as the sync cursor (independent of client clocks).
create sequence if not exists pillpack.change_seq;
grant usage on sequence pillpack.change_seq to authenticated, service_role;

create or replace function pillpack.touch_row()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  new.server_seq := nextval('pillpack.change_seq');
  new.server_updated_at := now();
  return new;
end;
$$;

-- ---------------------------------------------------------------------------
-- Tables
-- ---------------------------------------------------------------------------

create table if not exists pillpack.profiles (
  id uuid primary key,                      -- equals user_id (one profile per person)
  user_id uuid not null unique references auth.users (id) on delete cascade,
  display_name text check (char_length(display_name) <= 80),
  time_zone text check (char_length(time_zone) <= 64),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  deleted_at timestamptz,
  server_seq bigint not null default 0,
  server_updated_at timestamptz not null default now(),
  check (id = user_id)
);

create table if not exists pillpack.user_preferences (
  id uuid primary key,                      -- equals user_id
  user_id uuid not null unique references auth.users (id) on delete cascade,
  data jsonb not null default '{}'::jsonb check (jsonb_typeof(data) = 'object' and pg_column_size(data) < 32768),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  deleted_at timestamptz,
  server_seq bigint not null default 0,
  server_updated_at timestamptz not null default now(),
  check (id = user_id)
);

create table if not exists pillpack.consents (
  id uuid primary key,
  user_id uuid not null references auth.users (id) on delete cascade,
  kind text not null check (kind in ('cloud_sync', 'ai_insights', 'health_kit_read', 'notifications', 'terms')),
  granted boolean not null,
  policy_version text not null check (char_length(policy_version) <= 32),
  recorded_at timestamptz not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  deleted_at timestamptz,
  server_seq bigint not null default 0,
  server_updated_at timestamptz not null default now()
);

create table if not exists pillpack.medications (
  id uuid primary key,
  user_id uuid not null references auth.users (id) on delete cascade,
  name text not null check (char_length(name) between 1 and 200),
  brand_name text check (char_length(brand_name) <= 200),
  generic_name text check (char_length(generic_name) <= 200),
  rxcui text check (char_length(rxcui) <= 20),
  ndc text check (char_length(ndc) <= 20),
  form text not null default 'tablet'
    check (form in ('tablet', 'capsule', 'softgel', 'liquid', 'injection', 'inhaler', 'patch', 'topical', 'drops', 'spray', 'powder', 'other')),
  category text not null default 'medication' check (category in ('medication', 'vitamin', 'supplement')),
  strength numeric check (strength >= 0),
  strength_unit text check (char_length(strength_unit) <= 20),
  dose_amount numeric not null default 1 check (dose_amount > 0),
  dose_unit text not null default 'tablet' check (char_length(dose_unit) <= 20),
  shape text not null default 'round' check (char_length(shape) <= 20),
  color_hex text not null default '#F4A7B9' check (color_hex ~ '^#[0-9A-Fa-f]{6}$'),
  secondary_color_hex text check (secondary_color_hex ~ '^#[0-9A-Fa-f]{6}$'),
  imprint text check (char_length(imprint) <= 40),
  is_prescription boolean not null default true,
  is_prn boolean not null default false,
  prescriber text check (char_length(prescriber) <= 120),
  pharmacy_name text check (char_length(pharmacy_name) <= 120),
  pharmacy_phone text check (char_length(pharmacy_phone) <= 40),
  rx_number text check (char_length(rx_number) <= 60),
  instructions text check (char_length(instructions) <= 2000),
  food_instruction text not null default 'none'
    check (food_instruction in ('none', 'with_food', 'without_food', 'before_meal', 'after_meal', 'empty_stomach')),
  notes text check (char_length(notes) <= 4000),
  start_date date,
  end_date date,
  inventory_enabled boolean not null default false,
  low_stock_days integer not null default 7 check (low_stock_days between 0 and 365),
  prescription_expires_on date,
  refills_remaining integer check (refills_remaining between 0 and 99),
  photo_path text check (char_length(photo_path) <= 300),
  archived_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  deleted_at timestamptz,
  server_seq bigint not null default 0,
  server_updated_at timestamptz not null default now(),
  unique (id, user_id),
  check (end_date is null or start_date is null or end_date >= start_date)
);

create table if not exists pillpack.medication_schedules (
  id uuid primary key,
  user_id uuid not null references auth.users (id) on delete cascade,
  medication_id uuid not null,
  kind text not null check (kind in ('daily', 'weekdays', 'interval', 'cycle', 'as_needed')),
  times jsonb not null default '[]'::jsonb check (jsonb_typeof(times) = 'array' and jsonb_array_length(times) <= 24),
  weekdays jsonb not null default '[]'::jsonb check (jsonb_typeof(weekdays) = 'array'),
  interval_days integer check (interval_days between 1 and 365),
  cycle_on_days integer check (cycle_on_days between 1 and 365),
  cycle_off_days integer check (cycle_off_days between 0 and 365),
  anchor_date date,
  alternating_amounts jsonb not null default '[]'::jsonb check (jsonb_typeof(alternating_amounts) = 'array'),
  time_zone_mode text not null default 'floating' check (time_zone_mode in ('floating', 'fixed')),
  fixed_time_zone text check (char_length(fixed_time_zone) <= 64),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  deleted_at timestamptz,
  server_seq bigint not null default 0,
  server_updated_at timestamptz not null default now(),
  foreign key (medication_id, user_id) references pillpack.medications (id, user_id) on delete cascade
);
create unique index if not exists medication_schedules_one_live_per_med
  on pillpack.medication_schedules (medication_id) where deleted_at is null;

create table if not exists pillpack.reminder_configs (
  id uuid primary key,
  user_id uuid not null references auth.users (id) on delete cascade,
  medication_id uuid not null,
  enabled boolean not null default true,
  follow_up_minutes integer check (follow_up_minutes between 5 and 240),
  snooze_minutes integer not null default 10 check (snooze_minutes between 1 and 240),
  refill_reminders boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  deleted_at timestamptz,
  server_seq bigint not null default 0,
  server_updated_at timestamptz not null default now(),
  foreign key (medication_id, user_id) references pillpack.medications (id, user_id) on delete cascade
);
create unique index if not exists reminder_configs_one_live_per_med
  on pillpack.reminder_configs (medication_id) where deleted_at is null;

create table if not exists pillpack.dose_events (
  id uuid primary key,                      -- deterministic for scheduled doses (see app DoseKey)
  user_id uuid not null references auth.users (id) on delete cascade,
  medication_id uuid not null,
  scheduled_for timestamptz,                -- null for as-needed (PRN) doses
  status text not null check (status in ('taken', 'skipped', 'snoozed', 'missed')),
  amount numeric check (amount >= 0),
  taken_at timestamptz,
  snoozed_until timestamptz,
  source text not null default 'app' check (source in ('app', 'notification', 'widget', 'siri', 'import')),
  note text check (char_length(note) <= 1000),
  logged_at timestamptz not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  deleted_at timestamptz,
  server_seq bigint not null default 0,
  server_updated_at timestamptz not null default now(),
  foreign key (medication_id, user_id) references pillpack.medications (id, user_id) on delete cascade,
  check (status <> 'taken' or taken_at is not null)
);
-- One live record per scheduled slot: the database itself refuses double logging.
create unique index if not exists dose_events_one_per_slot
  on pillpack.dose_events (user_id, medication_id, scheduled_for)
  where scheduled_for is not null and deleted_at is null;
create index if not exists dose_events_user_time on pillpack.dose_events (user_id, coalesce(taken_at, scheduled_for, logged_at));

create table if not exists pillpack.refills (
  id uuid primary key,
  user_id uuid not null references auth.users (id) on delete cascade,
  medication_id uuid not null,
  quantity numeric not null check (quantity > 0),
  filled_on date not null,
  pharmacy_name text check (char_length(pharmacy_name) <= 120),
  rx_number text check (char_length(rx_number) <= 60),
  cost numeric check (cost >= 0),
  note text check (char_length(note) <= 1000),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  deleted_at timestamptz,
  server_seq bigint not null default 0,
  server_updated_at timestamptz not null default now(),
  foreign key (medication_id, user_id) references pillpack.medications (id, user_id) on delete cascade
);

create table if not exists pillpack.inventory_transactions (
  id uuid primary key,
  user_id uuid not null references auth.users (id) on delete cascade,
  medication_id uuid not null,
  delta numeric not null,
  kind text not null check (kind in ('initial', 'refill', 'dose', 'adjustment')),
  dose_event_id uuid references pillpack.dose_events (id) on delete cascade,
  refill_id uuid references pillpack.refills (id) on delete cascade,
  note text check (char_length(note) <= 500),
  occurred_at timestamptz not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  deleted_at timestamptz,
  server_seq bigint not null default 0,
  server_updated_at timestamptz not null default now(),
  foreign key (medication_id, user_id) references pillpack.medications (id, user_id) on delete cascade,
  check (kind <> 'dose' or dose_event_id is not null),
  check (kind <> 'refill' or refill_id is not null)
);
-- A dose can only ever take stock out once; a refill can only ever add stock once.
create unique index if not exists inventory_one_per_dose
  on pillpack.inventory_transactions (dose_event_id) where dose_event_id is not null and deleted_at is null;
create unique index if not exists inventory_one_per_refill
  on pillpack.inventory_transactions (refill_id) where refill_id is not null and deleted_at is null;

create table if not exists pillpack.medication_changes (
  id uuid primary key,
  user_id uuid not null references auth.users (id) on delete cascade,
  medication_id uuid not null,
  summary text not null check (char_length(summary) <= 500),
  changed_at timestamptz not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  deleted_at timestamptz,
  server_seq bigint not null default 0,
  server_updated_at timestamptz not null default now(),
  foreign key (medication_id, user_id) references pillpack.medications (id, user_id) on delete cascade
);

create table if not exists pillpack.journal_entries (
  id uuid primary key,
  user_id uuid not null references auth.users (id) on delete cascade,
  recorded_at timestamptz not null,
  mood smallint check (mood between 1 and 5),
  energy smallint check (energy between 1 and 5),
  sleep_quality smallint check (sleep_quality between 1 and 5),
  stress smallint check (stress between 1 and 5),
  appetite smallint check (appetite between 1 and 5),
  pain smallint check (pain between 0 and 10),
  headache smallint check (headache between 0 and 10),
  tags jsonb not null default '[]'::jsonb check (jsonb_typeof(tags) = 'array'),
  note text check (char_length(note) <= 8000),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  deleted_at timestamptz,
  server_seq bigint not null default 0,
  server_updated_at timestamptz not null default now(),
  unique (id, user_id)
);

create table if not exists pillpack.symptoms (
  id uuid primary key,
  user_id uuid not null references auth.users (id) on delete cascade,
  entry_id uuid,
  name text not null check (char_length(name) between 1 and 120),
  severity smallint not null check (severity between 0 and 10),
  suspected_medication_id uuid,
  is_side_effect boolean not null default false,
  recorded_at timestamptz not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  deleted_at timestamptz,
  server_seq bigint not null default 0,
  server_updated_at timestamptz not null default now(),
  foreign key (entry_id, user_id) references pillpack.journal_entries (id, user_id) on delete cascade,
  foreign key (suspected_medication_id, user_id) references pillpack.medications (id, user_id) on delete cascade
);

create table if not exists pillpack.health_observations (
  id uuid primary key,
  user_id uuid not null references auth.users (id) on delete cascade,
  entry_id uuid,
  kind text not null check (char_length(kind) between 1 and 60),
  value numeric not null,
  unit text check (char_length(unit) <= 20),
  recorded_at timestamptz not null,
  -- Apple Health samples are never uploaded: only values the person typed in.
  source text not null default 'manual' check (source = 'manual'),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  deleted_at timestamptz,
  server_seq bigint not null default 0,
  server_updated_at timestamptz not null default now(),
  foreign key (entry_id, user_id) references pillpack.journal_entries (id, user_id) on delete cascade
);

create table if not exists pillpack.generated_insights (
  id uuid primary key,
  user_id uuid not null references auth.users (id) on delete cascade,
  kind text not null check (kind in ('weekly_summary', 'monthly_summary', 'adherence_pattern', 'correlation', 'trend', 'appointment_questions')),
  method text not null check (method in ('statistical', 'ai_narrative')),
  title text not null check (char_length(title) <= 200),
  body text not null check (char_length(body) <= 8000),
  period_start timestamptz,
  period_end timestamptz,
  sources jsonb not null default '[]'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  deleted_at timestamptz,
  server_seq bigint not null default 0,
  server_updated_at timestamptz not null default now()
);

-- Service-role-only support tables (edge functions). No client grants or policies.
create table if not exists pillpack.ai_usage (
  user_id uuid not null references auth.users (id) on delete cascade,
  day date not null,
  calls integer not null default 0,
  primary key (user_id, day)
);
comment on table pillpack.ai_usage is 'pillpack: per-user daily counter for AI narrative calls (rate limiting). No content stored. Service role only.';

create table if not exists pillpack.drug_cache (
  key text primary key check (char_length(key) <= 300),
  payload jsonb not null,
  fetched_at timestamptz not null default now()
);
comment on table pillpack.drug_cache is 'pillpack: cached public responses from RxNorm / openFDA / DailyMed (no user data). Service role only.';

create table if not exists pillpack.api_rate (
  user_id uuid not null references auth.users (id) on delete cascade,
  bucket text not null,
  window_start timestamptz not null,
  calls integer not null default 0,
  primary key (user_id, bucket)
);
comment on table pillpack.api_rate is 'pillpack: per-user request counters for drug lookups (rate limiting). No content stored. Service role only.';

-- ---------------------------------------------------------------------------
-- Triggers, RLS, grants for user-owned tables
-- ---------------------------------------------------------------------------

do $$
declare
  t text;
  user_tables text[] := array[
    'profiles', 'user_preferences', 'consents', 'medications', 'medication_schedules',
    'reminder_configs', 'dose_events', 'refills', 'inventory_transactions', 'medication_changes',
    'journal_entries', 'symptoms', 'health_observations', 'generated_insights'
  ];
begin
  foreach t in array user_tables loop
    execute format('alter table pillpack.%I enable row level security', t);
    execute format('alter table pillpack.%I force row level security', t);
    execute format('drop trigger if exists touch_row on pillpack.%I', t);
    execute format('create trigger touch_row before insert or update on pillpack.%I for each row execute function pillpack.touch_row()', t);
    execute format('create index if not exists %I on pillpack.%I (user_id, server_seq)', t || '_user_seq', t);
    execute format('drop policy if exists pillpack_owner_all on pillpack.%I', t);
    execute format(
      'create policy pillpack_owner_all on pillpack.%I for all to authenticated
         using (user_id = (select auth.uid()))
         with check (user_id = (select auth.uid()))', t);
    execute format('revoke all on pillpack.%I from public, anon', t);
    execute format('grant select, insert, update, delete on pillpack.%I to authenticated', t);
    execute format('grant all on pillpack.%I to service_role', t);
  end loop;
end;
$$;

alter table pillpack.ai_usage enable row level security;
alter table pillpack.drug_cache enable row level security;
alter table pillpack.api_rate enable row level security;
revoke all on pillpack.ai_usage, pillpack.drug_cache, pillpack.api_rate from public, anon, authenticated;
grant all on pillpack.ai_usage, pillpack.drug_cache, pillpack.api_rate to service_role;

-- ---------------------------------------------------------------------------
-- Client API (public.pillpack_*), SECURITY INVOKER => RLS applies.
-- ---------------------------------------------------------------------------

create or replace function pillpack.sync_tables()
returns text[]
language sql
immutable
set search_path = ''
as $$
  -- Parent tables first so foreign keys are satisfied inside one push.
  select array[
    'profiles', 'user_preferences', 'consents', 'medications', 'medication_schedules',
    'reminder_configs', 'dose_events', 'refills', 'inventory_transactions', 'medication_changes',
    'journal_entries', 'symptoms', 'health_observations', 'generated_insights'
  ]::text[];
$$;

-- Upserts a batch of client rows. Last writer wins on the client's updated_at, so replaying a
-- push is harmless (idempotent) and an older edit never overwrites a newer one.
-- Returns {"applied": n, "stale": n, "rejected": [{"table","id","reason"}]}.
create or replace function public.pillpack_sync_push(changes jsonb)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  uid uuid := auth.uid();
  t text;
  row_data jsonb;
  table_cols text[];
  cols text;
  upd text;
  n integer;
  applied integer := 0;
  stale integer := 0;
  rejected jsonb := '[]'::jsonb;
  total integer := 0;
begin
  if uid is null then
    raise exception 'not signed in' using errcode = '28000';
  end if;
  if changes is null or jsonb_typeof(changes) <> 'object' then
    raise exception 'changes must be an object' using errcode = '22023';
  end if;

  foreach t in array pillpack.sync_tables() loop
    if not (changes ? t) then continue; end if;
    if jsonb_typeof(changes -> t) <> 'array' then
      raise exception 'changes.% must be an array', t using errcode = '22023';
    end if;
    total := total + jsonb_array_length(changes -> t);
    if total > 2000 then
      raise exception 'too many rows in one push' using errcode = '54000';
    end if;

    select array_agg(a.attname::text order by a.attnum)
      into table_cols
      from pg_attribute a
     where a.attrelid = format('pillpack.%I', t)::regclass
       and a.attnum > 0 and not a.attisdropped
       and a.attname not in ('server_seq', 'server_updated_at');

    for row_data in select value from jsonb_array_elements(changes -> t) loop
      begin
        if jsonb_typeof(row_data) <> 'object' or (row_data ->> 'id') is null or (row_data ->> 'updated_at') is null then
          raise exception 'id and updated_at are required' using errcode = '22023';
        end if;
        row_data := row_data || jsonb_build_object('user_id', uid);
        -- Only the columns the client sent, so omitted columns keep their defaults.
        select string_agg(quote_ident(c), ', ' order by c),
               string_agg(format('%1$I = excluded.%1$I', c), ', ' order by c)
                 filter (where c not in ('id', 'user_id', 'created_at'))
          into cols, upd
          from unnest(table_cols) c
         where row_data ? c;
        execute format(
          'insert into pillpack.%1$I (%2$s)
             select %2$s from jsonb_populate_record(null::pillpack.%1$I, $1)
           on conflict (id) do update set %3$s
             where pillpack.%1$I.updated_at < excluded.updated_at',
          t, cols, upd)
        using row_data;
        get diagnostics n = row_count;
        if n > 0 then applied := applied + 1; else stale := stale + 1; end if;
      exception
        when unique_violation or foreign_key_violation or check_violation
             or not_null_violation or invalid_text_representation or datetime_field_overflow
             or numeric_value_out_of_range or invalid_datetime_format or string_data_right_truncation
             or insufficient_privilege or invalid_parameter_value then
          rejected := rejected || jsonb_build_array(jsonb_build_object(
            'table', t, 'id', row_data ->> 'id', 'reason', sqlstate || ': ' || left(sqlerrm, 200)));
      end;
    end loop;
  end loop;

  return jsonb_build_object(
    'applied', applied,
    'stale', stale,
    'rejected', rejected
  );
end;
$$;

-- Returns this person's rows changed after `since` (a server_seq cursor), oldest first.
-- {"tables": {"medications": [...], ...}, "cursor": n, "has_more": bool}
create or replace function public.pillpack_sync_pull(since bigint default 0, max_rows integer default 1000)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  uid uuid := auth.uid();
  t text;
  lim integer := least(greatest(coalesce(max_rows, 1000), 1), 5000);
  upper_seq bigint;
  seqs_sql text := '';
  result jsonb := '{}'::jsonb;
  rows_json jsonb;
  more boolean;
begin
  if uid is null then
    raise exception 'not signed in' using errcode = '28000';
  end if;

  foreach t in array pillpack.sync_tables() loop
    seqs_sql := seqs_sql || case when seqs_sql = '' then '' else ' union all ' end
      || format('select server_seq from pillpack.%I where user_id = $1 and server_seq > $2', t);
  end loop;

  execute format('select max(server_seq), count(*) > $3 from (select server_seq from (%s) s order by server_seq limit $3 + 1) x', seqs_sql)
    into upper_seq, more
    using uid, coalesce(since, 0), lim;

  if more then
    -- The (lim+1)th row tells us there is more; only return up to the lim-th seq.
    execute format('select max(server_seq) from (select server_seq from (%s) s order by server_seq limit $3) x', seqs_sql)
      into upper_seq using uid, coalesce(since, 0), lim;
  end if;

  if upper_seq is null then
    return jsonb_build_object('tables', '{}'::jsonb, 'cursor', coalesce(since, 0), 'has_more', false);
  end if;

  foreach t in array pillpack.sync_tables() loop
    execute format(
      'select coalesce(jsonb_agg(to_jsonb(r) - ''user_id'' order by r.server_seq), ''[]''::jsonb)
         from pillpack.%I r where r.user_id = $1 and r.server_seq > $2 and r.server_seq <= $3', t)
      into rows_json using uid, coalesce(since, 0), upper_seq;
    if jsonb_array_length(rows_json) > 0 then
      result := result || jsonb_build_object(t, rows_json);
    end if;
  end loop;

  return jsonb_build_object('tables', result, 'cursor', upper_seq, 'has_more', more);
end;
$$;

-- Creates the profile row on first sign-in (never via a trigger on auth.users).
create or replace function public.pillpack_ensure_profile(p_display_name text default null, p_time_zone text default null)
returns void
language plpgsql
security invoker
set search_path = ''
as $$
declare
  uid uuid := auth.uid();
begin
  if uid is null then
    raise exception 'not signed in' using errcode = '28000';
  end if;
  insert into pillpack.profiles (id, user_id, display_name, time_zone)
  values (uid, uid, left(p_display_name, 80), left(p_time_zone, 64))
  on conflict (id) do update
     set time_zone = coalesce(excluded.time_zone, pillpack.profiles.time_zone),
         display_name = coalesce(pillpack.profiles.display_name, excluded.display_name),
         updated_at = now();
end;
$$;

-- Everything Pillpack stores about the caller, as one JSON document.
create or replace function public.pillpack_export_my_data()
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  uid uuid := auth.uid();
  t text;
  result jsonb := jsonb_build_object('exported_at', now(), 'user_id', uid, 'format', 'pillpack-export-v1');
  rows_json jsonb;
begin
  if uid is null then
    raise exception 'not signed in' using errcode = '28000';
  end if;
  foreach t in array pillpack.sync_tables() loop
    execute format(
      'select coalesce(jsonb_agg(to_jsonb(r) - ''server_seq'' - ''server_updated_at'' order by r.created_at), ''[]''::jsonb)
         from pillpack.%I r where r.user_id = $1', t)
      into rows_json using uid;
    result := result || jsonb_build_object(t, rows_json);
  end loop;
  return result;
end;
$$;

-- Permanently removes every Pillpack row owned by the caller (photos are removed by the
-- pillpack-account edge function). Other FillSign apps' data is untouched.
create or replace function public.pillpack_delete_my_data()
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  uid uuid := auth.uid();
  t text;
  n integer;
  total integer := 0;
  child_first text[] := array[
    'inventory_transactions', 'symptoms', 'health_observations', 'dose_events', 'refills',
    'medication_changes', 'reminder_configs', 'medication_schedules', 'journal_entries',
    'medications', 'generated_insights', 'consents', 'user_preferences', 'profiles'
  ];
begin
  if uid is null then
    raise exception 'not signed in' using errcode = '28000';
  end if;
  foreach t in array child_first loop
    execute format('delete from pillpack.%I where user_id = $1', t) using uid;
    get diagnostics n = row_count;
    total := total + n;
  end loop;
  return jsonb_build_object('deleted_rows', total);
end;
$$;

-- Data retention: hard-deletes history older than keep_days (doses, journal, symptoms,
-- observations, insights, inventory/medication-change history). Medications themselves stay.
create or replace function public.pillpack_apply_retention(keep_days integer)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  uid uuid := auth.uid();
  cutoff timestamptz;
  total integer := 0;
  n integer;
begin
  if uid is null then
    raise exception 'not signed in' using errcode = '28000';
  end if;
  if keep_days is null or keep_days < 30 then
    raise exception 'keep_days must be at least 30' using errcode = '22023';
  end if;
  cutoff := now() - make_interval(days => keep_days);
  delete from pillpack.symptoms where user_id = uid and recorded_at < cutoff; get diagnostics n = row_count; total := total + n;
  delete from pillpack.health_observations where user_id = uid and recorded_at < cutoff; get diagnostics n = row_count; total := total + n;
  delete from pillpack.journal_entries where user_id = uid and recorded_at < cutoff; get diagnostics n = row_count; total := total + n;
  delete from pillpack.generated_insights where user_id = uid and created_at < cutoff; get diagnostics n = row_count; total := total + n;
  delete from pillpack.medication_changes where user_id = uid and changed_at < cutoff; get diagnostics n = row_count; total := total + n;
  -- Inventory stays correct: fold the removed ledger rows into one opening balance per medication.
  insert into pillpack.inventory_transactions (id, user_id, medication_id, delta, kind, note, occurred_at, updated_at)
  select gen_random_uuid(), uid, medication_id, sum(delta), 'adjustment', 'Opening balance (older history removed)', cutoff, now()
    from pillpack.inventory_transactions
   where user_id = uid and occurred_at < cutoff and deleted_at is null
   group by medication_id
  having sum(delta) <> 0;
  delete from pillpack.inventory_transactions where user_id = uid and occurred_at < cutoff
     and not (kind = 'adjustment' and note = 'Opening balance (older history removed)' and occurred_at = cutoff);
  get diagnostics n = row_count; total := total + n;
  delete from pillpack.dose_events where user_id = uid and coalesce(taken_at, scheduled_for, logged_at) < cutoff
     and id not in (select dose_event_id from pillpack.inventory_transactions where dose_event_id is not null);
  get diagnostics n = row_count; total := total + n;
  return jsonb_build_object('deleted_rows', total, 'cutoff', cutoff);
end;
$$;

do $$
declare
  f text;
begin
  foreach f in array array[
    'pillpack_sync_push(jsonb)', 'pillpack_sync_pull(bigint, integer)', 'pillpack_ensure_profile(text, text)',
    'pillpack_export_my_data()', 'pillpack_delete_my_data()', 'pillpack_apply_retention(integer)'
  ] loop
    execute format('revoke all on function public.%s from public, anon', f);
    execute format('grant execute on function public.%s to authenticated, service_role', f);
  end loop;
end;
$$;
revoke all on function pillpack.touch_row() from public, anon;
revoke all on function pillpack.sync_tables() from public, anon;
grant execute on function pillpack.sync_tables() to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Storage: private bucket for medication photos, one folder per person.
-- ---------------------------------------------------------------------------

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('pillpack-photos', 'pillpack-photos', false, 5242880, array['image/jpeg', 'image/png', 'image/heic'])
on conflict (id) do nothing;

drop policy if exists pillpack_photos_select on storage.objects;
drop policy if exists pillpack_photos_insert on storage.objects;
drop policy if exists pillpack_photos_update on storage.objects;
drop policy if exists pillpack_photos_delete on storage.objects;

create policy pillpack_photos_select on storage.objects for select to authenticated
  using (bucket_id = 'pillpack-photos' and (storage.foldername(name))[1] = (select auth.uid())::text);
create policy pillpack_photos_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'pillpack-photos' and (storage.foldername(name))[1] = (select auth.uid())::text);
create policy pillpack_photos_update on storage.objects for update to authenticated
  using (bucket_id = 'pillpack-photos' and (storage.foldername(name))[1] = (select auth.uid())::text)
  with check (bucket_id = 'pillpack-photos' and (storage.foldername(name))[1] = (select auth.uid())::text);
create policy pillpack_photos_delete on storage.objects for delete to authenticated
  using (bucket_id = 'pillpack-photos' and (storage.foldername(name))[1] = (select auth.uid())::text);
