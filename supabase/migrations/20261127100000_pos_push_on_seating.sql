-- ============================================================================
-- TableVue · Migration 0006.2 · Push to POS only when the party is in the venue with a table
-- Target: Supabase, PostgreSQL 15+. Runs after 0006.1. Idempotent. Behaviour change (Umair, 27 Nov).
--
-- Before: every insert/update of a reservation queued a 'pos.sync_reservation' job, including
--         pending web requests and bookings weeks away.
-- After:  POS jobs are queued only when the reservation is in the venue (status arrived or seated)
--         AND has at least one active table:
--           pos.open_table    first push (host seats the party, or assigns a table number to an
--                             arrived party, or a pre-assigned party arrives)
--           pos.update_table  table moved / joined / covers changed after the open
--           pos.cancel_table  the party leaves arrived/seated for cancelled, no_show or back to
--                             confirmed after an open was sent (undo by staff)
--         Moving arrived -> seated with the same table and covers sends nothing new.
--         'completed' sends nothing: the POS closes the check on payment.
-- Delivery stays asynchronous: jobs go to integration_jobs (outbox); the worker calls the POS.
-- Payload carries no guest name, phone, email or allergy data (data minimisation).
-- Status contract unchanged.
-- ============================================================================
begin;

-- Old "every change" trigger is retired.
drop trigger if exists reservations_enqueue_pos on public.reservations;

create index if not exists integration_jobs_pos_res_idx
  on public.integration_jobs (integration_id, (payload ->> 'reservation_id'), ((payload ->> 'seq')::int))
  where kind like 'pos.%';

-- Core: decide and queue one job per active POS integration of the restaurant.
create or replace function app.pos_sync_table(p_reservation_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare
  r public.reservations; p record; v_last jsonb; v_kind text; v_payload jsonb; v_seq int;
  v_tables jsonb; v_in_venue boolean;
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
    select j.payload, count(*) over () into v_last, v_seq
      from public.integration_jobs j
     where j.integration_id = p.id and j.kind like 'pos.%'
       and j.payload ->> 'reservation_id' = r.id::text
     order by (j.payload ->> 'seq')::int desc limit 1;
    v_seq := coalesce(v_seq, 0);

    if v_in_venue then
      if v_last is null or v_last ->> 'event' = 'cancel_table' then
        v_kind := 'open_table';
      elsif v_last -> 'tables' = v_tables and (v_last ->> 'covers')::int = r.party_size then
        continue;                                    -- nothing the POS cares about changed
      else
        v_kind := 'update_table';
      end if;
    elsif v_last is not null and v_last ->> 'event' <> 'cancel_table'
          and r.status in ('cancelled','no_show','confirmed','booked','pending') then
      v_kind := 'cancel_table';
    else
      continue;
    end if;

    v_payload := jsonb_build_object(
      'event', v_kind,
      'reservation_id', r.id,
      'ref', r.confirmation_code,
      'restaurant_id', r.restaurant_id,
      'status', r.status,
      'covers', r.party_size,
      'tables', case when v_kind = 'cancel_table' then v_last -> 'tables' else v_tables end,
      'starts_at', r.starts_at,
      'occurred_at', now(),
      'seq', v_seq + 1);
    insert into public.integration_jobs (org_id, restaurant_id, integration_id, kind, idempotency_key, payload)
    values (r.org_id, r.restaurant_id, p.id, 'pos.' || v_kind,
            p.id || ':' || r.id || ':' || (v_seq + 1), v_payload)
    on conflict (kind, idempotency_key) do nothing;
  end loop;
end $$;
revoke all on function app.pos_sync_table(uuid) from public, anon, authenticated;

create or replace function app.reservations_pos_sync() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.status is distinct from old.status or new.party_size is distinct from old.party_size then
    perform app.pos_sync_table(new.id);
  end if;
  return null;
end $$;
create or replace trigger reservations_pos_sync
  after update of status, party_size on public.reservations
  for each row execute function app.reservations_pos_sync();

create or replace function app.reservation_tables_pos_sync() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  perform app.pos_sync_table(coalesce(new.reservation_id, old.reservation_id));
  return null;
end $$;
create or replace trigger reservation_tables_pos_sync
  after insert or update or delete on public.reservation_tables
  for each row execute function app.reservation_tables_pos_sync();

commit;
