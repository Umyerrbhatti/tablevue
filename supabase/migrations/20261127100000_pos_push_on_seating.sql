-- ============================================================================
-- TableVue · Migration 0006.2 · Push to POS only when the party is in the venue with a table
-- Target: Supabase, PostgreSQL 15+. Runs after 0006.1. Idempotent. Behaviour change (Umair, 27 Nov).
--
-- Before: every insert/update of a reservation queued a 'pos.sync_reservation' job, including
--         pending web requests and bookings weeks away.
-- After:  POS jobs are queued only when the reservation is in the venue (status arrived or seated)
--         AND has at least one active table:
--           pos.open_table    first push (host seats the party, assigns a table number to an
--                             arrived party, or a party with a pre-assigned table arrives)
--           pos.update_table  table moved / joined / covers changed after the open
--           pos.cancel_table  after an open: all tables removed, seating undone (back to
--                             confirmed/booked/pending), cancelled or no_show
--         arrived -> seated with the same table and covers sends nothing new.
--         'completed' sends nothing: the POS closes the check on payment.
-- Decisions are taken at COMMIT (deferred constraint triggers), so a table move done as
-- remove + add in one transaction is a single update_table, never cancel + open (QA P-1).
-- What was last sent per (integration, reservation) lives in pos_sync_state, not in the job rows,
-- so purging old jobs can never reuse a sequence number or drop an event (QA P-3).
-- Re-activating a paused/disabled integration (or adding one mid-service) re-syncs open parties
-- and closes ghost tables (QA P-2).
-- Delivery stays asynchronous: jobs go to integration_jobs (outbox); the worker calls the POS
-- in seq order per reservation and retries; clients retry on SQLSTATE 40001.
-- Catch-up covers reservations that ended within the last day; an integration paused for longer
-- relies on the POS auto-closing stale checks.
-- Unassigning a table = DELETE from reservation_tables (is_active is derived from the booking
-- status by a trigger and cannot be set by the client).
-- Payload carries no guest name, phone, email or allergy data (data minimisation).
-- Covers = party_size. Status contract unchanged.
-- ============================================================================
begin;

-- Old "every change" trigger is retired.
drop trigger if exists reservations_enqueue_pos on public.reservations;

-- Authoritative "last sent" per integration and reservation.
create table if not exists public.pos_sync_state (
  integration_id  uuid not null references public.pos_integrations (id) on delete cascade,
  reservation_id  uuid not null references public.reservations (id) on delete cascade,
  restaurant_id   uuid not null,
  last_seq        int  not null check (last_seq > 0),
  last_event      text not null check (last_event in ('open_table','update_table','cancel_table')),
  last_payload    jsonb not null,
  updated_at      timestamptz not null default now(),
  primary key (integration_id, reservation_id)
);
alter table public.pos_sync_state enable row level security;   -- no policies: server only
revoke all on public.pos_sync_state from anon, authenticated;
revoke truncate on public.pos_sync_state from service_role;
drop trigger if exists pos_sync_state_no_truncate on public.pos_sync_state;
create trigger pos_sync_state_no_truncate before truncate on public.pos_sync_state
  for each statement execute function app.forbid_truncate();

-- Core: decide and queue one job per active POS integration of the restaurant.
create or replace function app.pos_sync_table(p_reservation_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare
  r public.reservations; p record; s public.pos_sync_state; v_kind text; v_payload jsonb;
  v_seq int; v_tables jsonb; v_in_venue boolean; v_open boolean;
begin
  -- Serialise per reservation so two concurrent edits cannot both decide "open".
  perform pg_advisory_xact_lock(hashtextextended('pos:' || p_reservation_id::text, 0));
  select * into r from public.reservations where id = p_reservation_id;
  if r.id is null then return; end if;

  select coalesce(jsonb_agg(jsonb_build_object('table_id', t.id, 'label', t.label) order by t.label), '[]'::jsonb)
    into v_tables
    from public.reservation_tables rt join public.tables t on t.id = rt.table_id
   where rt.reservation_id = r.id and rt.is_active;
  v_in_venue := r.status in ('arrived','seated') and jsonb_array_length(v_tables) > 0;

  for p in select id from public.pos_integrations
            where restaurant_id = r.restaurant_id and status in ('active','degraded') loop
    select * into s from public.pos_sync_state
     where integration_id = p.id and reservation_id = r.id for update;
    v_open := s.last_event is not null and s.last_event <> 'cancel_table';

    if v_in_venue then
      if not v_open then
        v_kind := 'open_table';
      elsif s.last_payload -> 'tables' = v_tables and (s.last_payload ->> 'covers')::int = r.party_size then
        continue;                                    -- nothing the POS cares about changed
      else
        v_kind := 'update_table';
      end if;
    elsif v_open and r.status <> 'completed' then
      v_kind := 'cancel_table';
    else
      continue;
    end if;

    v_seq := coalesce(s.last_seq, 0) + 1;
    v_payload := jsonb_build_object(
      'event', v_kind,
      'reservation_id', r.id,
      'ref', r.confirmation_code,
      'restaurant_id', r.restaurant_id,
      'status', r.status,
      'covers', r.party_size,
      'tables', case when v_kind = 'cancel_table' then s.last_payload -> 'tables' else v_tables end,
      'starts_at', r.starts_at,
      'occurred_at', now(),
      'seq', v_seq);
    begin
      insert into public.integration_jobs (org_id, restaurant_id, integration_id, kind, idempotency_key, payload)
      values (r.org_id, r.restaurant_id, p.id, 'pos.' || v_kind, p.id || ':' || r.id || ':' || v_seq, v_payload);
    exception when unique_violation then
      -- A concurrent transaction already sent this seq (only possible under REPEATABLE READ /
      -- SERIALIZABLE). Surface it as a serialization failure so clients retry (QA P-5).
      raise exception 'concurrent POS sync for reservation %, retry', r.id using errcode = '40001';
    end;
    insert into public.pos_sync_state (integration_id, reservation_id, restaurant_id, last_seq, last_event, last_payload)
    values (p.id, r.id, r.restaurant_id, v_seq, v_kind, v_payload)
    on conflict (integration_id, reservation_id) do update
      set last_seq = excluded.last_seq, last_event = excluded.last_event,
          last_payload = excluded.last_payload, updated_at = now();
  end loop;
end $$;
revoke all on function app.pos_sync_table(uuid) from public, anon, authenticated;

-- Triggers: evaluated at commit, on the final state of the transaction.
create or replace function app.reservations_pos_sync() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  perform app.pos_sync_table(new.id);
  return null;
end $$;
drop trigger if exists reservations_pos_sync on public.reservations;
create constraint trigger reservations_pos_sync
  after update of status, party_size on public.reservations
  deferrable initially deferred
  for each row execute function app.reservations_pos_sync();

create or replace function app.reservation_tables_pos_sync() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  perform app.pos_sync_table(case when tg_op = 'DELETE' then old.reservation_id else new.reservation_id end);
  return null;
end $$;
drop trigger if exists reservation_tables_pos_sync on public.reservation_tables;
create constraint trigger reservation_tables_pos_sync
  after insert or update or delete on public.reservation_tables
  deferrable initially deferred
  for each row execute function app.reservation_tables_pos_sync();

-- Catch-up when an integration becomes active (added mid-service, or re-activated).
create or replace function app.pos_integrations_catch_up() returns trigger
language plpgsql security definer set search_path = '' as $$
declare v_id uuid;
begin
  if new.status not in ('active','degraded') then return null; end if;
  if tg_op = 'UPDATE' and old.status in ('active','degraded') then return null; end if;
  for v_id in
    select r.id from public.reservations r
     where r.restaurant_id = new.restaurant_id
       and r.ends_at > now() - interval '1 day'               -- today's service only
       and (r.status in ('arrived','seated')
            or exists (select 1 from public.pos_sync_state s
                        where s.integration_id = new.id and s.reservation_id = r.id
                          and s.last_event <> 'cancel_table'))
  loop
    perform app.pos_sync_table(v_id);
  end loop;
  return null;
end $$;
drop trigger if exists pos_integrations_catch_up on public.pos_integrations;
create trigger pos_integrations_catch_up
  after insert or update of status on public.pos_integrations
  for each row execute function app.pos_integrations_catch_up();

comment on column public.reservation_tables.is_active is
  'Derived from the reservation status by trigger; clients cannot set it. To unassign a table, DELETE the row.';

revoke all on function app.reservations_pos_sync(), app.reservation_tables_pos_sync(),
  app.pos_integrations_catch_up() from public, anon, authenticated;

commit;
