-- ============================================================================
-- TableVue · Migration 0004 · Versioned deposit terms + compute-on-read guest flags (rebased onto 0002/0003)
-- Target: Supabase, PostgreSQL 15+. Runs after 0003. Idempotent.
-- print_jobs / agent_heartbeats from the original draft are dropped here in favour of 0005 (agents).
-- ============================================================================
begin;

-- Legacy constraint from the retired base file; a no-op on 0002, kept for environments that had it.
alter table public.reservations drop constraint if exists res_date_future;

-- ---------------------------------------------------------------------------
-- 1. Deposit terms written by each restaurant; every saved text is an immutable version
-- ---------------------------------------------------------------------------
alter table public.deposit_policies add column if not exists terms_text    text;
alter table public.deposit_policies add column if not exists terms_version int not null default 0;

create table if not exists public.deposit_terms_versions (
  policy_id      uuid not null,
  version        int  not null check (version > 0),
  restaurant_id  uuid not null,
  terms_text     text not null check (length(btrim(terms_text)) > 0),
  sha256         text not null,
  created_by     uuid default auth.uid(),
  created_at     timestamptz not null default now(),
  primary key (policy_id, version),
  constraint dtv_rest_policy_version_uq unique (restaurant_id, policy_id, version),
  foreign key (restaurant_id, policy_id) references public.deposit_policies (restaurant_id, id) on delete restrict
);
create or replace trigger deposit_terms_versions_append_only before update or delete on public.deposit_terms_versions
  for each row execute function app.forbid_change();

-- Saving new text bumps terms_version; the AFTER trigger stores the exact text as that version.
create or replace function app.deposit_policies_terms_before() returns trigger
language plpgsql set search_path = '' as $$
begin
  if tg_op = 'INSERT' then
    new.terms_version := case when coalesce(btrim(new.terms_text), '') = '' then 0 else 1 end;
  elsif new.terms_text is distinct from old.terms_text then
    if coalesce(btrim(new.terms_text), '') = '' then
      raise exception 'terms text cannot be cleared once published' using errcode = '22023';
    end if;
    new.terms_version := old.terms_version + 1;
  else
    new.terms_version := old.terms_version;
  end if;
  new.updated_at := now();
  return new;
end $$;
create or replace trigger deposit_policies_terms_before before insert or update on public.deposit_policies
  for each row execute function app.deposit_policies_terms_before();

create or replace function app.deposit_policies_terms_after() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.terms_version > 0 and (tg_op = 'INSERT' or new.terms_version <> old.terms_version) then
    insert into public.deposit_terms_versions (policy_id, version, restaurant_id, terms_text, sha256)
    values (new.id, new.terms_version, new.restaurant_id, new.terms_text,
            encode(sha256(convert_to(new.terms_text, 'UTF8')), 'hex'))
    on conflict do nothing;
  end if;
  return null;
end $$;
create or replace trigger deposit_policies_terms_after after insert or update of terms_text on public.deposit_policies
  for each row execute function app.deposit_policies_terms_after();

-- Each deposit points at the exact version the guest accepted.
alter table public.deposits add column if not exists terms_policy_id   uuid;
alter table public.deposits add column if not exists terms_version     int;
alter table public.deposits add column if not exists terms_accepted    boolean not null default false;
alter table public.deposits add column if not exists terms_accepted_at timestamptz;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'deposits_terms_version_fk') then
    alter table public.deposits add constraint deposits_terms_version_fk
      foreign key (restaurant_id, terms_policy_id, terms_version)
      references public.deposit_terms_versions (restaurant_id, policy_id, version) on delete restrict;
  end if;
end $$;
alter table public.deposits drop constraint if exists deposits_terms_required;
alter table public.deposits add constraint deposits_terms_required check (
  amount = 0 or (terms_accepted and terms_version is not null and terms_policy_id is not null
                 and terms_accepted_at is not null)) not valid;   -- NOT VALID keeps any pre-existing rows

-- Terms acceptance is a fact at booking time: it cannot be rewritten later.
create or replace function app.deposits_terms_frozen() returns trigger
language plpgsql set search_path = '' as $$
begin
  if old.terms_accepted and (new.terms_policy_id, new.terms_version, new.terms_accepted, new.terms_accepted_at)
     is distinct from (old.terms_policy_id, old.terms_version, old.terms_accepted, old.terms_accepted_at) then
    raise exception 'accepted terms cannot be changed' using errcode = '42501';
  end if;
  return new;
end $$;
create or replace trigger deposits_terms_frozen before update on public.deposits
  for each row execute function app.deposits_terms_frozen();

-- ---------------------------------------------------------------------------
-- 2. Guest visit stats per restaurant, rolling 12 months by business date. Computed on read.
--    security_invoker = true: the caller's RLS applies, so properties never see each other's guests.
-- ---------------------------------------------------------------------------
create or replace view public.guest_visit_stats with (security_invoker = true) as
select r.restaurant_id,
       r.guest_id,
       count(*) filter (where r.status = 'completed')                         as visits_12m,
       count(*) filter (where r.status = 'cancelled')                         as cancels_12m,
       count(*) filter (where r.status = 'no_show')                           as noshows_12m,
       count(*) filter (where r.status in ('completed','cancelled','no_show')) as closed_12m,
       case when count(*) filter (where r.status in ('completed','cancelled','no_show')) = 0 then null
            else round(count(*) filter (where r.status = 'cancelled')::numeric
                       / count(*) filter (where r.status in ('completed','cancelled','no_show')), 4)
       end                                                                    as cancel_rate,
       max(r.starts_at) filter (where r.status = 'completed')                 as last_visit_at
  from public.reservations r
  join public.restaurants rest on rest.id = r.restaurant_id
 where r.guest_id is not null
   and r.starts_at >= now() - interval '12 months 1 day'
   and app.business_date_at(r.starts_at, rest.timezone, (rest.settings ->> 'business_day_cutoff_hour')::int)
       between (app.business_date_at(now(), rest.timezone, (rest.settings ->> 'business_day_cutoff_hour')::int) - interval '12 months')::date
           and app.business_date_at(now(), rest.timezone, (rest.settings ->> 'business_day_cutoff_hour')::int)
 group by r.restaurant_id, r.guest_id;

-- Thresholds from restaurants.settings -> guest_flags (validated by restaurants_settings_ok in 0003).
create or replace function public.guest_flags_for_restaurant(p_restaurant_id uuid)
returns table (guest_id uuid, visits_12m bigint, cancels_12m bigint, noshows_12m bigint, cancel_rate numeric,
               frequent_guest boolean, frequent_canceller boolean, no_show_risk boolean)
language sql stable security invoker set search_path = '' as $$
  with cfg as (
    select coalesce((settings -> 'guest_flags' ->> 'frequent_visits')::int, 5)       as frequent_visits,
           coalesce((settings -> 'guest_flags' ->> 'cancel_count')::int, 2)          as cancel_count,
           coalesce((settings -> 'guest_flags' ->> 'cancel_rate_pct')::numeric, 30)  as cancel_rate_pct,
           coalesce((settings -> 'guest_flags' ->> 'min_bookings')::int, 3)          as min_bookings,
           coalesce((settings -> 'guest_flags' ->> 'no_show_count')::int, 2)         as no_show_count
      from public.restaurants where id = p_restaurant_id
  )
  select s.guest_id, s.visits_12m, s.cancels_12m, s.noshows_12m, s.cancel_rate,
         s.visits_12m >= cfg.frequent_visits,
         s.closed_12m >= cfg.min_bookings
           and (s.cancels_12m >= cfg.cancel_count or coalesce(s.cancel_rate, 0) * 100 >= cfg.cancel_rate_pct),
         s.closed_12m >= cfg.min_bookings and s.noshows_12m >= cfg.no_show_count
    from public.guest_visit_stats s cross join cfg
   where s.restaurant_id = p_restaurant_id
$$;

-- Single-guest variant for the reservation drawer (always returns one row).
create or replace function public.guest_flags(p_restaurant_id uuid, p_guest_id uuid)
returns table (frequent_guest boolean, frequent_canceller boolean, no_show_risk boolean)
language sql stable security invoker set search_path = '' as $$
  select coalesce(f.frequent_guest, false), coalesce(f.frequent_canceller, false), coalesce(f.no_show_risk, false)
    from (select 1) one
    left join public.guest_flags_for_restaurant(p_restaurant_id) f on f.guest_id = p_guest_id
$$;
revoke all on function public.guest_flags_for_restaurant(uuid), public.guest_flags(uuid, uuid) from public, anon;
grant execute on function public.guest_flags_for_restaurant(uuid), public.guest_flags(uuid, uuid) to authenticated;
revoke all on public.guest_visit_stats from anon;
grant select on public.guest_visit_stats to authenticated;

-- ---------------------------------------------------------------------------
-- 3. Retire the draft print tables (replaced by 0005 agents + print_jobs)
-- ---------------------------------------------------------------------------
do $$ begin
  if to_regclass('public.agent_heartbeats') is not null then
    execute 'drop table public.agent_heartbeats';
  end if;
  if to_regclass('public.print_jobs') is not null
     and exists (select 1 from information_schema.columns
                 where table_schema = 'public' and table_name = 'print_jobs' and column_name = 'site_id') then
    execute 'drop table public.print_jobs';   -- draft shape (text site_id); 0005 recreates it
  end if;
end $$;

-- ---------------------------------------------------------------------------
-- 4. RLS on the new table
-- ---------------------------------------------------------------------------
alter table public.deposit_terms_versions enable row level security;
revoke all on public.deposit_terms_versions from anon;
revoke insert, update, delete on public.deposit_terms_versions from authenticated;
drop policy if exists dtv_select on public.deposit_terms_versions;
create policy dtv_select on public.deposit_terms_versions for select to authenticated
  using (restaurant_id in (select app.accessible_restaurant_ids('host')));

commit;
