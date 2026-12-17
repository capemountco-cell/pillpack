-- Pillpack database tests: isolation between people, idempotent sync, duplicate-dose refusal,
-- inventory ledger uniqueness and the "no raw HealthKit data" guarantee.
-- Runs as a sequence of assertions; any failure raises and aborts (psql -v ON_ERROR_STOP=1).
-- Safe to run on a real project only inside a transaction that is rolled back (see bottom).

begin;

insert into auth.users (id, email) values
  ('11111111-1111-4111-8111-111111111111', 'alice@example.test'),
  ('22222222-2222-4222-8222-222222222222', 'bob@example.test')
on conflict do nothing;

create or replace function pg_temp.act_as(uid text) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', uid, 'role', 'authenticated')::text, true);
  execute 'set local role authenticated';
end $$;

create or replace function pg_temp.assert(ok boolean, msg text) returns void language plpgsql as $$
begin
  if ok is not true then raise exception 'ASSERTION FAILED: %', msg; end if;
  raise notice 'ok - %', msg;
end $$;

-- ---------------------------------------------------------------- Alice writes her data
select pg_temp.act_as('11111111-1111-4111-8111-111111111111');
select public.pillpack_ensure_profile('Alice', 'America/New_York');

select pg_temp.assert(
  (public.pillpack_sync_push($j${
    "medications": [{"id": "aaaaaaaa-0000-4000-8000-000000000001", "name": "Sertraline", "strength": 50,
                     "strength_unit": "mg", "form": "tablet", "dose_amount": 1, "dose_unit": "tablet",
                     "color_hex": "#F4A7B9", "inventory_enabled": true,
                     "updated_at": "2026-12-01T08:00:00Z", "created_at": "2026-12-01T08:00:00Z"}],
    "medication_schedules": [{"id": "aaaaaaaa-0000-4000-8000-0000000000a1", "medication_id": "aaaaaaaa-0000-4000-8000-000000000001",
                     "kind": "daily", "times": [{"hour": 8, "minute": 0}], "updated_at": "2026-12-01T08:00:00Z"}],
    "dose_events": [{"id": "aaaaaaaa-0000-4000-8000-0000000000d1", "medication_id": "aaaaaaaa-0000-4000-8000-000000000001",
                     "scheduled_for": "2026-12-02T13:00:00Z", "status": "taken", "taken_at": "2026-12-02T13:05:00Z",
                     "amount": 1, "logged_at": "2026-12-02T13:05:00Z", "updated_at": "2026-12-02T13:05:00Z"}],
    "inventory_transactions": [
      {"id": "aaaaaaaa-0000-4000-8000-0000000000e1", "medication_id": "aaaaaaaa-0000-4000-8000-000000000001", "delta": 30,
       "kind": "initial", "occurred_at": "2026-12-01T08:00:00Z", "updated_at": "2026-12-01T08:00:00Z"},
      {"id": "aaaaaaaa-0000-4000-8000-0000000000e2", "medication_id": "aaaaaaaa-0000-4000-8000-000000000001", "delta": -1,
       "kind": "dose", "dose_event_id": "aaaaaaaa-0000-4000-8000-0000000000d1",
       "occurred_at": "2026-12-02T13:05:00Z", "updated_at": "2026-12-02T13:05:00Z"}]
  }$j$::jsonb) ->> 'applied')::int = 5,
  'alice pushes medication, schedule, dose and two inventory rows');

-- Replaying the same push changes nothing (idempotent).
select pg_temp.assert(
  (public.pillpack_sync_push($j${"dose_events": [{"id": "aaaaaaaa-0000-4000-8000-0000000000d1",
     "medication_id": "aaaaaaaa-0000-4000-8000-000000000001", "scheduled_for": "2026-12-02T13:00:00Z",
     "status": "taken", "taken_at": "2026-12-02T13:05:00Z", "amount": 1, "logged_at": "2026-12-02T13:05:00Z",
     "updated_at": "2026-12-02T13:05:00Z"}]}$j$::jsonb) ->> 'stale')::int = 1,
  'replaying an identical push is a no-op');

-- An older edit never overwrites a newer one.
select public.pillpack_sync_push($j${"dose_events": [{"id": "aaaaaaaa-0000-4000-8000-0000000000d1",
   "medication_id": "aaaaaaaa-0000-4000-8000-000000000001", "scheduled_for": "2026-12-02T13:00:00Z",
   "status": "skipped", "logged_at": "2026-12-02T13:00:00Z", "updated_at": "2026-12-02T12:00:00Z"}]}$j$::jsonb);
select pg_temp.assert(
  (select status from pillpack.dose_events where id = 'aaaaaaaa-0000-4000-8000-0000000000d1') = 'taken',
  'last writer wins: stale skipped does not replace newer taken');

-- A second record for the same scheduled slot is refused (duplicate dose prevention).
select pg_temp.assert(
  jsonb_array_length(public.pillpack_sync_push($j${"dose_events": [{"id": "aaaaaaaa-0000-4000-8000-0000000000d2",
     "medication_id": "aaaaaaaa-0000-4000-8000-000000000001", "scheduled_for": "2026-12-02T13:00:00Z",
     "status": "taken", "taken_at": "2026-12-02T13:06:00Z", "logged_at": "2026-12-02T13:06:00Z",
     "updated_at": "2026-12-02T13:06:00Z"}]}$j$::jsonb) -> 'rejected') = 1,
  'second dose record for the same slot is rejected');

-- One dose can only take stock out once.
select pg_temp.assert(
  jsonb_array_length(public.pillpack_sync_push($j${"inventory_transactions": [{"id": "aaaaaaaa-0000-4000-8000-0000000000e3",
     "medication_id": "aaaaaaaa-0000-4000-8000-000000000001", "delta": -1, "kind": "dose",
     "dose_event_id": "aaaaaaaa-0000-4000-8000-0000000000d1", "occurred_at": "2026-12-02T13:05:00Z",
     "updated_at": "2026-12-02T13:07:00Z"}]}$j$::jsonb) -> 'rejected') = 1,
  'a dose cannot decrement inventory twice');

select pg_temp.assert(
  (select sum(delta) from pillpack.inventory_transactions where deleted_at is null) = 29,
  'inventory ledger sums to 29');

-- Raw Apple Health samples are refused.
select pg_temp.assert(
  jsonb_array_length(public.pillpack_sync_push($j${"health_observations": [{"id": "aaaaaaaa-0000-4000-8000-0000000000f1",
     "kind": "heart_rate", "value": 62, "unit": "bpm", "source": "healthkit",
     "recorded_at": "2026-12-02T13:00:00Z", "updated_at": "2026-12-02T13:00:00Z"}]}$j$::jsonb) -> 'rejected') = 1,
  'health observations from HealthKit are rejected by the database');

-- Pull returns her rows and a cursor; pulling again from that cursor returns nothing.
select pg_temp.assert(
  jsonb_array_length(public.pillpack_sync_pull(0, 1000) -> 'tables' -> 'medications') = 1,
  'alice pulls her medication');
select pg_temp.assert(
  (public.pillpack_sync_pull((public.pillpack_sync_pull(0, 1000) ->> 'cursor')::bigint, 1000) -> 'tables') = '{}'::jsonb,
  'pulling from the latest cursor returns no rows');
select pg_temp.assert(
  (public.pillpack_sync_pull(0, 2) ->> 'has_more')::boolean,
  'pull pages when more rows than max_rows');

reset role;

-- ---------------------------------------------------------------- Bob cannot see or touch it
select pg_temp.act_as('22222222-2222-4222-8222-222222222222');

select pg_temp.assert((select count(*) from pillpack.medications) = 0, 'bob sees no medications');
select pg_temp.assert((select count(*) from pillpack.dose_events) = 0, 'bob sees no dose events');
select pg_temp.assert(public.pillpack_sync_pull(0, 1000) -> 'tables' = '{}'::jsonb, 'bob pulls nothing');
select pg_temp.assert(
  (select count(*) from jsonb_array_elements(public.pillpack_export_my_data() -> 'medications')) = 0,
  'bob export contains none of alice''s data');

-- Bob tries to overwrite Alice's medication by id: rejected, not applied.
select pg_temp.assert(
  (public.pillpack_sync_push($j${"medications": [{"id": "aaaaaaaa-0000-4000-8000-000000000001", "name": "Hijacked",
     "updated_at": "2030-01-01T00:00:00Z"}]}$j$::jsonb) ->> 'applied')::int = 0,
  'bob cannot overwrite alice''s medication');

-- Bob cannot attach a dose to Alice's medication (composite foreign key).
select pg_temp.assert(
  jsonb_array_length(public.pillpack_sync_push($j${"dose_events": [{"id": "bbbbbbbb-0000-4000-8000-0000000000d1",
     "medication_id": "aaaaaaaa-0000-4000-8000-000000000001", "status": "taken", "taken_at": "2026-12-02T13:05:00Z",
     "logged_at": "2026-12-02T13:05:00Z", "updated_at": "2026-12-02T13:05:00Z"}]}$j$::jsonb) -> 'rejected') = 1,
  'bob cannot log a dose against alice''s medication');

-- Direct writes with a forged user_id are blocked by RLS.
do $$ begin
  insert into pillpack.journal_entries (id, user_id, recorded_at, updated_at)
  values ('bbbbbbbb-0000-4000-8000-0000000000c1', '11111111-1111-4111-8111-111111111111', now(), now());
  raise exception 'ASSERTION FAILED: forged insert succeeded';
exception when insufficient_privilege then
  raise notice 'ok - forged user_id insert is blocked by RLS';
end $$;

-- Bob deleting "his" data does not touch Alice's.
select public.pillpack_delete_my_data();
reset role;
select pg_temp.assert(
  (select count(*) from pillpack.medications where user_id = '11111111-1111-4111-8111-111111111111') = 1,
  'alice''s data survives bob deleting his account data');
select pg_temp.assert(
  (select name from pillpack.medications where id = 'aaaaaaaa-0000-4000-8000-000000000001') = 'Sertraline',
  'alice''s medication name unchanged');

-- ---------------------------------------------------------------- Anonymous callers get nothing
set local role anon;
do $$ begin
  perform public.pillpack_sync_pull(0, 10);
  raise exception 'ASSERTION FAILED: anon could call pillpack_sync_pull';
exception when insufficient_privilege then
  raise notice 'ok - anon cannot call pillpack RPCs';
end $$;
do $$ begin
  perform count(*) from pillpack.medications;
  raise exception 'ASSERTION FAILED: anon could read pillpack.medications';
exception when insufficient_privilege then
  raise notice 'ok - anon cannot read the pillpack schema';
end $$;
reset role;

-- ---------------------------------------------------------------- Retention keeps inventory exact
select pg_temp.act_as('11111111-1111-4111-8111-111111111111');
update pillpack.inventory_transactions set occurred_at = now() - interval '400 days', updated_at = now()
 where id = 'aaaaaaaa-0000-4000-8000-0000000000e1';
select public.pillpack_apply_retention(365);
select pg_temp.assert(
  (select sum(delta) from pillpack.inventory_transactions where deleted_at is null) = 29,
  'retention folds old ledger rows into an opening balance (stock still 29)');

-- ---------------------------------------------------------------- Full delete
select public.pillpack_delete_my_data();
select pg_temp.assert((select count(*) from pillpack.medications) = 0, 'alice can delete all her data');
reset role;

rollback;
