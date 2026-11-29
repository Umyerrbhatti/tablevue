-- ============================================================================
-- TableVue · Migration 0005 · On-site agents (print, POS connector) and print queue
-- Target: Supabase, PostgreSQL 15+. Runs after 0002. Idempotent.
-- Replaces the print_jobs / agent_heartbeats drafts in 0004 (text site_id, text agent_id).
--
-- Model: each device signs in as its own Supabase auth user (role "authenticated").
-- A device is an agent because it has a row in public.agents, not because of a DB role.
-- Devices never hold the service-role key. All device writes go through RPCs below.
-- ============================================================================
begin;

create table if not exists public.agents (
  id             uuid primary key default gen_random_uuid(),
  org_id         uuid not null,
  restaurant_id  uuid not null,
  kind           text not null check (kind in ('print','pos_connector')),
  name           text not null check (length(btrim(name)) between 1 and 60),
  auth_user_id   uuid not null unique references auth.users (id) on delete restrict,
  is_active      boolean not null default true,
  last_seen_at   timestamptz,
  agent_version  text,
  info           jsonb not null default '{}',      -- printers, IP, OS; reported by heartbeat
  created_at     timestamptz not null default now(),
  constraint agents_rest_id_uq unique (restaurant_id, id),
  foreign key (org_id, restaurant_id) references public.restaurants (org_id, id)
);

create table if not exists public.print_jobs (
  id             uuid primary key default gen_random_uuid(),
  org_id         uuid not null,
  restaurant_id  uuid not null,
  agent_id       uuid,                              -- null = any active print agent at the restaurant
  printer_id     text not null,
  kind           text not null check (kind in ('check','chit','test')),
  payload        jsonb not null default '{}'
                 check (not (payload ?| array['phone','phone_e164','email'])),   -- no contact PII on paper
  status         text not null default 'pending' check (status in ('pending','claimed','done','failed')),
  attempts       int not null default 0,
  max_attempts   int not null default 5,
  error          text,
  claimed_by     uuid,
  claimed_at     timestamptz,
  finished_at    timestamptz,
  created_by     uuid,
  created_at     timestamptz not null default now(),
  foreign key (org_id, restaurant_id)   references public.restaurants (org_id, id),
  foreign key (restaurant_id, agent_id)   references public.agents (restaurant_id, id),
  foreign key (restaurant_id, claimed_by) references public.agents (restaurant_id, id)
);
create index if not exists print_jobs_queue_idx on public.print_jobs (restaurant_id, status, created_at)
  where status in ('pending','claimed');
create index if not exists agents_restaurant_idx on public.agents (restaurant_id) where is_active;

-- ---------------------------------------------------------------------------
-- Helper: the calling device, or no row.
-- ---------------------------------------------------------------------------
create or replace function app.current_agent() returns public.agents
language sql stable security definer set search_path = '' as $$
  select a.* from public.agents a where a.auth_user_id = (select auth.uid()) and a.is_active
$$;

-- ---------------------------------------------------------------------------
-- Device RPCs
-- ---------------------------------------------------------------------------
-- Returns server time so the agent can detect clock skew.
create or replace function public.agent_heartbeat(p_version text, p_info jsonb default '{}')
returns timestamptz language plpgsql security definer set search_path = '' as $$
declare v_agent public.agents;
begin
  v_agent := app.current_agent();
  if v_agent.id is null then raise exception 'not an active agent' using errcode = '42501'; end if;
  update public.agents set last_seen_at = now(), agent_version = p_version, info = coalesce(p_info, '{}')
   where id = v_agent.id;
  return now();
end $$;

-- Claims up to p_limit jobs: pending ones, plus claims older than p_stale_seconds (crashed device).
create or replace function public.claim_print_jobs(p_limit int default 10, p_stale_seconds int default 120)
returns setof public.print_jobs language plpgsql security definer set search_path = '' as $$
declare v_agent public.agents;
begin
  v_agent := app.current_agent();
  if v_agent.id is null or v_agent.kind <> 'print' then
    raise exception 'not an active print agent' using errcode = '42501';
  end if;
  update public.agents set last_seen_at = now() where id = v_agent.id;
  return query
  with picked as (
    select j.id from public.print_jobs j
     where j.restaurant_id = v_agent.restaurant_id
       and (j.agent_id is null or j.agent_id = v_agent.id)
       and (j.status = 'pending'
            or (j.status = 'claimed' and j.claimed_at < now() - make_interval(secs => p_stale_seconds)))
       and j.attempts < j.max_attempts
     order by j.created_at
     limit least(greatest(p_limit, 1), 50)
     for update skip locked
  )
  update public.print_jobs j
     set status = 'claimed', claimed_by = v_agent.id, claimed_at = now(), attempts = j.attempts + 1
    from picked where j.id = picked.id
  returning j.*;
end $$;

-- Success -> done. Failure -> back to pending until max_attempts, then failed.
create or replace function public.complete_print_job(p_job_id uuid, p_success boolean, p_error text default null)
returns public.print_jobs language plpgsql security definer set search_path = '' as $$
declare v_agent public.agents; v_job public.print_jobs;
begin
  v_agent := app.current_agent();
  if v_agent.id is null then raise exception 'not an active agent' using errcode = '42501'; end if;
  update public.print_jobs j
     set status = case when p_success then 'done'
                       when j.attempts >= j.max_attempts then 'failed' else 'pending' end,
         error = case when p_success then null else left(p_error, 500) end,
         finished_at = case when p_success or j.attempts >= j.max_attempts then now() end,
         claimed_by = case when p_success or j.attempts >= j.max_attempts then j.claimed_by end,
         claimed_at = case when p_success or j.attempts >= j.max_attempts then j.claimed_at end
   where j.id = p_job_id and j.claimed_by = v_agent.id and j.status = 'claimed'
  returning j.* into v_job;
  if v_job.id is null then
    raise exception 'job % is not claimed by this agent', p_job_id using errcode = 'P0002';
  end if;
  return v_job;
end $$;

-- Staff RPC (host+). Payload is built by the app; contact PII is rejected by the CHECK.
create or replace function public.enqueue_print_job(
  p_restaurant_id uuid, p_printer_id text, p_kind text, p_payload jsonb, p_agent_id uuid default null)
returns uuid language plpgsql security definer set search_path = '' as $$
declare v_id uuid; v_org uuid;
begin
  if not app.has_role(p_restaurant_id, 'host') then
    raise exception 'no access to restaurant' using errcode = '42501';
  end if;
  select org_id into strict v_org from public.restaurants where id = p_restaurant_id;
  insert into public.print_jobs (org_id, restaurant_id, agent_id, printer_id, kind, payload, created_by)
  values (v_org, p_restaurant_id, p_agent_id, p_printer_id, p_kind, coalesce(p_payload, '{}'), (select auth.uid()))
  returning id into v_id;
  return v_id;
end $$;

revoke all on function public.agent_heartbeat(text, jsonb), public.claim_print_jobs(int, int),
  public.complete_print_job(uuid, boolean, text),
  public.enqueue_print_job(uuid, text, text, jsonb, uuid) from public, anon;
grant execute on function public.agent_heartbeat(text, jsonb), public.claim_print_jobs(int, int),
  public.complete_print_job(uuid, boolean, text),
  public.enqueue_print_job(uuid, text, text, jsonb, uuid) to authenticated;

-- ---------------------------------------------------------------------------
-- RLS: reads only. No client INSERT/UPDATE/DELETE on either table; RPCs do the writes.
-- ---------------------------------------------------------------------------
alter table public.agents enable row level security;
alter table public.print_jobs enable row level security;
revoke all on public.agents, public.print_jobs from anon;
revoke insert, update, delete on public.agents, public.print_jobs from authenticated;

drop policy if exists agents_select on public.agents;
create policy agents_select on public.agents for select to authenticated
  using (restaurant_id in (select app.accessible_restaurant_ids('manager'))
         or auth_user_id = (select auth.uid()));

drop policy if exists print_jobs_select on public.print_jobs;
create policy print_jobs_select on public.print_jobs for select to authenticated
  using (restaurant_id in (select app.accessible_restaurant_ids('host'))
         or (restaurant_id = (select (app.current_agent()).restaurant_id)
             and status in ('pending','claimed')));

commit;
