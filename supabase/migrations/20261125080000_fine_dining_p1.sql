-- ============================================================================
-- TableVue · Migration 0003 · Fine-dining P1 (rebased onto 0002)
-- Service periods, business date, dynamic deposits, allergens, session events,
-- POS checks / payments / splits / comps, ZATCA invoices, PDPL consents, daily covers.
-- Target: Supabase, PostgreSQL 15+. Runs after 0002. Idempotent.
--
-- Rebase changes vs the original draft:
--   * gen_random_uuid() (no uuid-ossp); starts_at/ends_at instead of reservation_date
--   * composite tenant FKs everywhere; RLS + policies + anon revoke on every new table
--   * one audit log (0002's), extended with `reason`; append-only financial and event tables
--   * business date from restaurants.timezone + settings.business_day_cutoff_hour
--   * restaurants.settings validated by CHECK (numeric keys must be numeric and in range)
--   * ZATCA ICV + previous hash allocated under a per-restaurant locked counter
--   * guest_allergens drives the system Allergy tag on the guest and their active bookings
-- ============================================================================
begin;

do $$
begin
  if to_regclass('public.audit_log') is null or to_regclass('public.reservation_tables') is null then
    raise exception 'Migration 0002 must be applied first';
  end if;
end $$;

-- ---------------------------------------------------------------------------
-- 1. Restaurant tax identity, settings validation, business date
-- ---------------------------------------------------------------------------
alter table public.restaurants add column if not exists cr_number  text;
alter table public.restaurants add column if not exists vat_number text;
alter table public.restaurants add column if not exists vat_rate   numeric(5,4) not null default 0.15;
alter table public.restaurants drop constraint if exists restaurants_vat_number_format;
alter table public.restaurants add constraint restaurants_vat_number_format
  check (vat_number is null or vat_number ~ '^3[0-9]{13}3$');   -- KSA VAT: 15 digits, starts and ends with 3

create or replace function app.json_num_in(v jsonb, lo numeric, hi numeric, int_only boolean default true)
returns boolean language sql immutable set search_path = '' as $$
  select case
    when v is null or v = 'null'::jsonb then true
    when jsonb_typeof(v) <> 'number' then false
    else (v::text)::numeric between lo and hi
         and (not int_only or (v::text)::numeric = trunc((v::text)::numeric))
  end
$$;

-- Every numeric setting the database reads must be a number in range, so reads can cast safely.
create or replace function app.restaurant_settings_ok(s jsonb)
returns boolean language sql immutable set search_path = '' as $$
  select case
    when s is null then true
    when jsonb_typeof(s) <> 'object' then false
    when not app.json_num_in(s -> 'business_day_cutoff_hour', 0, 6) then false
    when s -> 'guest_flags' is null then true
    when jsonb_typeof(s -> 'guest_flags') <> 'object' then false
    else app.json_num_in(s -> 'guest_flags' -> 'frequent_visits', 1, 1000)
     and app.json_num_in(s -> 'guest_flags' -> 'cancel_count',    1, 1000)
     and app.json_num_in(s -> 'guest_flags' -> 'cancel_rate_pct', 0, 100, false)
     and app.json_num_in(s -> 'guest_flags' -> 'min_bookings',    1, 1000)
     and app.json_num_in(s -> 'guest_flags' -> 'no_show_count',   1, 1000)
  end
$$;
alter table public.restaurants drop constraint if exists restaurants_settings_ok;
alter table public.restaurants add constraint restaurants_settings_ok check (app.restaurant_settings_ok(settings));

-- Business date: local time minus the cut-off hour (default 4), so a 00:30 cover counts for the evening before.
create or replace function app.business_date_at(p_ts timestamptz, p_tz text, p_cutoff_hour int)
returns date language sql stable set search_path = '' as $$
  select ((p_ts at time zone p_tz) - make_interval(hours => coalesce(p_cutoff_hour, 4)))::date
$$;

create or replace function app.business_date(p_restaurant uuid, p_ts timestamptz default now())
returns date language sql stable security definer set search_path = '' as $$
  select app.business_date_at(p_ts, r.timezone, (r.settings ->> 'business_day_cutoff_hour')::int)
  from public.restaurants r where r.id = p_restaurant
$$;
grant execute on function app.business_date(uuid, timestamptz) to authenticated;

-- ---------------------------------------------------------------------------
-- 2. Service periods
-- ---------------------------------------------------------------------------
create table if not exists public.service_periods (
  id                     uuid primary key default gen_random_uuid(),
  restaurant_id          uuid not null references public.restaurants (id) on delete cascade,
  name                   text not null,
  weekdays               smallint[] not null default '{0,1,2,3,4,5,6}',   -- 0 = Sunday
  first_seating          time not null,
  last_seating           time not null,
  slot_minutes           smallint not null default 15 check (slot_minutes in (15,30,60)),
  covers_cap_per_30      smallint not null default 30 check (covers_cap_per_30 > 0),
  default_duration_mins  smallint not null default 90 check (default_duration_mins > 0),
  sort_order             smallint not null default 0,
  active                 boolean not null default true,
  created_at             timestamptz not null default now(),
  constraint service_periods_times_ok check (first_seating <> last_seating),   -- last < first = runs past midnight
  constraint service_periods_weekdays_ok check (weekdays <@ '{0,1,2,3,4,5,6}'::smallint[]),
  constraint service_periods_name_uq unique (restaurant_id, name),
  constraint service_periods_rest_id_uq unique (restaurant_id, id)
);

-- A service as minutes on its business day; an overnight service (last < first) extends past 1440.
create or replace function app.service_minutes(p_first time, p_last time) returns int4range
language sql immutable set search_path = '' as $$
  select int4range((extract(epoch from p_first) / 60)::int,
                   (extract(epoch from p_last) / 60)::int + case when p_last < p_first then 1440 else 0 end, '[]')
$$;

create or replace function app.service_periods_no_overlap() returns trigger
language plpgsql set search_path = '' as $$
begin
  if new.active and exists (
    select 1 from public.service_periods o
    where o.restaurant_id = new.restaurant_id and o.id <> new.id and o.active
      and o.weekdays && new.weekdays
      and app.service_minutes(new.first_seating, new.last_seating) && app.service_minutes(o.first_seating, o.last_seating)) then
    raise exception 'service period "%" overlaps another active service on the same weekday', new.name
      using errcode = 'check_violation';
  end if;
  return new;
end $$;
create or replace trigger service_periods_no_overlap before insert or update on public.service_periods
  for each row execute function app.service_periods_no_overlap();

alter table public.reservations add column if not exists service_period_id uuid;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'res_service_period_fk') then
    alter table public.reservations add constraint res_service_period_fk
      foreign key (restaurant_id, service_period_id) references public.service_periods (restaurant_id, id)
      on delete set null (service_period_id);
  end if;
end $$;
create index if not exists res_service_idx on public.reservations (restaurant_id, service_period_id, starts_at);

-- Fill service_period_id from the local seating time when the client leaves it empty.
create or replace function app.reservations_assign_period() returns trigger
language plpgsql security definer set search_path = '' as $$
declare v_local timestamp; v_bdate date;
begin
  if new.service_period_id is not null then return new; end if;
  select new.starts_at at time zone r.timezone,
         app.business_date_at(new.starts_at, r.timezone, (r.settings ->> 'business_day_cutoff_hour')::int)
    into v_local, v_bdate
    from public.restaurants r where r.id = new.restaurant_id;
  -- Weekday of the business date, so a 00:30 cover on Saturday belongs to Friday's dinner.
  select sp.id into new.service_period_id
    from public.service_periods sp
   where sp.restaurant_id = new.restaurant_id and sp.active
     and extract(dow from v_bdate)::smallint = any (sp.weekdays)
     and case when sp.first_seating <= sp.last_seating
              then v_local::time between sp.first_seating and sp.last_seating
              else v_local::time >= sp.first_seating or v_local::time <= sp.last_seating end
   order by sp.sort_order limit 1;
  return new;
end $$;
create or replace trigger reservations_assign_period before insert or update of starts_at, service_period_id
  on public.reservations for each row execute function app.reservations_assign_period();

-- ---------------------------------------------------------------------------
-- 3. Deposit policies and deposits
-- ---------------------------------------------------------------------------
create table if not exists public.deposit_policies (
  id                   uuid primary key default gen_random_uuid(),
  restaurant_id        uuid not null references public.restaurants (id) on delete cascade,
  service_period_id    uuid,                                   -- null = restaurant default
  model                text not null default 'none'
                       check (model in ('none','per_cover','per_table','fixed_per_booking')),
  amount               numeric(10,2) not null default 0 check (amount >= 0),
  currency             char(3) not null default 'SAR',
  min_party            smallint not null default 1 check (min_party >= 1),
  refund_before_hours  smallint not null default 48 check (refund_before_hours >= 0),
  forfeit_on_no_show   boolean not null default true,
  no_show_fee          numeric(10,2) not null default 0 check (no_show_fee >= 0),
  updated_at           timestamptz not null default now(),
  constraint deposit_policies_rest_id_uq unique (restaurant_id, id),
  constraint deposit_policies_scope_uq unique nulls not distinct (restaurant_id, service_period_id),
  foreign key (restaurant_id, service_period_id) references public.service_periods (restaurant_id, id) on delete cascade
);

create or replace function public.deposit_quote(p_restaurant uuid, p_service uuid, p_party int, p_tables int)
returns numeric language plpgsql stable set search_path = '' as $$
declare pol public.deposit_policies%rowtype;
begin
  select * into pol from public.deposit_policies where restaurant_id = p_restaurant and service_period_id = p_service;
  if not found then
    select * into pol from public.deposit_policies where restaurant_id = p_restaurant and service_period_id is null;
  end if;
  if not found or pol.model = 'none' or p_party < pol.min_party then return 0; end if;
  return case pol.model
    when 'per_cover'         then pol.amount * p_party
    when 'per_table'         then pol.amount * greatest(p_tables, 1)
    when 'fixed_per_booking' then pol.amount
  end;
end $$;

create table if not exists public.deposits (
  id              uuid primary key default gen_random_uuid(),
  restaurant_id   uuid not null,
  reservation_id  uuid not null,
  model           text not null check (model in ('none','per_cover','per_table','fixed_per_booking')),
  basis_quantity  smallint not null check (basis_quantity >= 0),
  unit_amount     numeric(10,2) not null check (unit_amount >= 0),
  amount          numeric(10,2) not null check (amount >= 0),
  currency        char(3) not null default 'SAR',
  status          text not null default 'required'
                  check (status in ('required','collected','refunded','forfeited','applied','waived')),
  method          text check (method in ('cash','mada','visa_mastercard','apple_pay','bank_transfer','link')),
  external_ref    text,                                   -- gateway reference only; never card data
  waived_reason   text,
  created_at      timestamptz not null default now(),
  updated_at      timestamptz not null default now(),
  constraint deposits_waive_reason check (status <> 'waived' or waived_reason is not null),
  foreign key (restaurant_id, reservation_id) references public.reservations (restaurant_id, id) on delete restrict
);

-- Waive, refund and forfeit are manager decisions.
create or replace function app.deposits_guard() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if tg_op = 'UPDATE' then
    new.restaurant_id := old.restaurant_id;
    new.reservation_id := old.reservation_id;
    new.updated_at := now();
  end if;
  if new.status in ('waived','refunded','forfeited')
     and (tg_op = 'INSERT' or new.status is distinct from old.status)
     and not app.is_service() and not app.has_role(new.restaurant_id, 'manager') then
    raise exception 'only a manager can mark a deposit %', new.status using errcode = '42501';
  end if;
  return new;
end $$;
create or replace trigger deposits_guard before insert or update on public.deposits
  for each row execute function app.deposits_guard();

-- ---------------------------------------------------------------------------
-- 4. Allergens (catalogue + structured guest profile)
-- ---------------------------------------------------------------------------
create table if not exists public.allergen_catalog (
  code        text primary key,
  group_code  text not null check (group_code in ('eu14','local','dietary')),
  name_en     text not null,
  name_ar     text not null,
  sort_order  smallint not null default 0,
  is_active   boolean not null default true
);
insert into public.allergen_catalog (code, group_code, name_en, name_ar, sort_order) values
  ('gluten','eu14','Cereals with gluten (wheat, barley, rye, oats)','الحبوب المحتوية على الغلوتين',1),
  ('crustaceans','eu14','Crustaceans (shrimp, crab, lobster)','القشريات (الروبيان، السرطان، الكركند)',2),
  ('eggs','eu14','Eggs','البيض',3),
  ('fish','eu14','Fish','الأسماك',4),
  ('peanuts','eu14','Peanuts','الفول السوداني',5),
  ('soy','eu14','Soybeans','فول الصويا',6),
  ('milk','eu14','Milk and lactose','الحليب واللاكتوز',7),
  ('tree_nuts','eu14','Tree nuts (almond, walnut, cashew, hazelnut)','المكسرات (اللوز، الجوز، الكاجو، البندق)',8),
  ('celery','eu14','Celery','الكرفس',9),
  ('mustard','eu14','Mustard','الخردل',10),
  ('sesame','eu14','Sesame','السمسم',11),
  ('sulphites','eu14','Sulphur dioxide and sulphites','ثاني أكسيد الكبريت والكبريتيات',12),
  ('lupin','eu14','Lupin','الترمس',13),
  ('molluscs','eu14','Molluscs (mussels, oysters, squid)','الرخويات (بلح البحر، المحار، الحبار)',14),
  ('dates','local','Dates and date syrup','التمر ودبس التمر',20),
  ('cardamom','local','Cardamom','الهيل',21),
  ('saffron','local','Saffron','الزعفران',22),
  ('ghee','local','Ghee (clarified butter)','السمن البلدي',23),
  ('rose_water','local','Rose water','ماء الورد',24),
  ('tahini','local','Tahini (sesame paste)','الطحينة',25),
  ('pine_nuts','local','Pine nuts','الصنوبر',26),
  ('honey','local','Honey','العسل',27),
  ('halal_only','dietary','Halal only','حلال فقط',40),
  ('no_pork_gelatin','dietary','No pork or gelatin','بدون لحم خنزير أو جيلاتين',41),
  ('no_alcohol_food','dietary','No alcohol in food','بدون كحول في الطعام',42),
  ('vegetarian','dietary','Vegetarian','نباتي',43),
  ('vegan','dietary','Vegan','نباتي صرف (فيغان)',44)
on conflict (code) do update set group_code = excluded.group_code, name_en = excluded.name_en,
  name_ar = excluded.name_ar, sort_order = excluded.sort_order;

create table if not exists public.guest_allergens (
  id              uuid primary key default gen_random_uuid(),
  org_id          uuid not null,
  guest_id        uuid not null,
  allergen_code   text not null references public.allergen_catalog (code),
  severity        text not null default 'allergy'
                  check (severity in ('preference','intolerance','allergy','anaphylaxis')),
  epipen_carried  boolean not null default false,
  source          text not null default 'guest' check (source in ('guest','staff','pos')),
  verified_by     uuid,
  verified_at     timestamptz,
  notes           text,
  created_at      timestamptz not null default now(),
  constraint guest_allergens_uq unique (guest_id, allergen_code),
  constraint guest_allergens_epipen check (severity = 'anaphylaxis' or not epipen_carried),
  foreign key (org_id, guest_id)    references public.guests (org_id, id) on delete cascade,
  foreign key (org_id, verified_by) references public.staff_profiles (org_id, id) on delete set null (verified_by)
);

create or replace function app.guest_allergens_before() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  select g.org_id into strict new.org_id from public.guests g where g.id = new.guest_id;
  if tg_op = 'UPDATE' then new.guest_id := old.guest_id; end if;
  return new;
end $$;
create or replace trigger guest_allergens_before before insert or update on public.guest_allergens
  for each row execute function app.guest_allergens_before();

-- Does this guest have a medical (non-dietary, non-preference) allergen on file?
create or replace function app.guest_has_medical_allergen(p_guest uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.guest_allergens ga
                 join public.allergen_catalog c on c.code = ga.allergen_code
                 where ga.guest_id = p_guest and ga.severity <> 'preference' and c.group_code <> 'dietary')
$$;

-- Structured allergens are the source of the system Allergy tag. Tags are added, never auto-removed.
create or replace function app.tag_guest_allergy(p_guest uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare v_org uuid; v_tag uuid;
begin
  select org_id into v_org from public.guests where id = p_guest;
  select id into v_tag from public.tags where org_id = v_org and system_key = 'allergy';
  if v_tag is null then return; end if;
  insert into public.guest_tags (guest_id, tag_id, org_id, source)
  values (p_guest, v_tag, v_org, 'auto') on conflict do nothing;
  insert into public.reservation_tags (reservation_id, tag_id, org_id, restaurant_id, source)
  select r.id, v_tag, r.org_id, r.restaurant_id, 'auto'
    from public.reservations r
   where r.guest_id = p_guest and r.status in ('booked','confirmed','arrived','seated') and r.ends_at > now()
  on conflict do nothing;
end $$;

create or replace function app.guest_allergens_after() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if app.guest_has_medical_allergen(new.guest_id) then perform app.tag_guest_allergy(new.guest_id); end if;
  return null;
end $$;
create or replace trigger guest_allergens_after after insert or update of severity, allergen_code on public.guest_allergens
  for each row execute function app.guest_allergens_after();

-- New or re-assigned bookings inherit the Allergy tag from the guest profile.
create or replace function app.reservations_allergy_from_profile() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.guest_id is not null and app.guest_has_medical_allergen(new.guest_id) then
    perform app.tag_guest_allergy(new.guest_id);
  end if;
  return null;
end $$;
create or replace trigger reservations_allergy_from_profile after insert or update of guest_id on public.reservations
  for each row execute function app.reservations_allergy_from_profile();

-- ---------------------------------------------------------------------------
-- 5. Audit (0002's log) + append-only helper + table session events
-- ---------------------------------------------------------------------------
alter table public.audit_log add column if not exists reason text;

create or replace function app.forbid_change() returns trigger
language plpgsql set search_path = '' as $$
begin raise exception '% is append-only', tg_table_name using errcode = 'insufficient_privilege'; end $$;

do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'table_sessions_rest_id_uq') then
    alter table public.table_sessions add constraint table_sessions_rest_id_uq unique (restaurant_id, id);
  end if;
end $$;

create table if not exists public.table_session_events (
  id                bigint generated always as identity primary key,
  restaurant_id     uuid not null references public.restaurants (id) on delete cascade,
  table_session_id  uuid,
  reservation_id    uuid,
  table_id          uuid,
  event             text not null check (event in ('seated','course_fired','course_served','check_dropped','paid','cleared','moved')),
  course_no         smallint check (course_no is null or course_no > 0),
  actor_user_id     uuid default auth.uid(),
  occurred_at       timestamptz not null default now(),
  meta              jsonb not null default '{}',
  foreign key (restaurant_id, table_session_id) references public.table_sessions (restaurant_id, id) on delete set null (table_session_id),
  foreign key (restaurant_id, reservation_id)   references public.reservations (restaurant_id, id)   on delete set null (reservation_id),
  foreign key (restaurant_id, table_id)         references public.tables (restaurant_id, id)         on delete set null (table_id)
);
create or replace trigger table_session_events_append_only before update or delete on public.table_session_events
  for each row execute function app.forbid_change();

-- ---------------------------------------------------------------------------
-- 6. POS checks, payments, splits, comps
-- ---------------------------------------------------------------------------
create table if not exists public.pos_checks (
  id                uuid primary key default gen_random_uuid(),
  org_id            uuid not null,
  restaurant_id     uuid not null,
  integration_id    uuid references public.pos_integrations (id) on delete set null,
  external_id       text,
  table_session_id  uuid,
  reservation_id    uuid,
  status            text not null default 'open' check (status in ('open','closed','void')),
  subtotal          numeric(12,2) not null default 0,
  vat_amount        numeric(12,2) not null default 0,
  total             numeric(12,2) not null default 0,
  currency          char(3) not null default 'SAR',
  opened_at         timestamptz not null default now(),
  closed_at         timestamptz,
  constraint pos_checks_rest_id_uq unique (restaurant_id, id),
  constraint pos_checks_external_uq unique (integration_id, external_id),
  foreign key (org_id, restaurant_id)           references public.restaurants (org_id, id),
  foreign key (restaurant_id, table_session_id) references public.table_sessions (restaurant_id, id) on delete set null (table_session_id),
  foreign key (restaurant_id, reservation_id)   references public.reservations (restaurant_id, id)   on delete set null (reservation_id)
);

create table if not exists public.payments (
  id             uuid primary key default gen_random_uuid(),
  restaurant_id  uuid not null,
  check_id       uuid not null,
  kind           text not null default 'payment' check (kind in ('payment','refund')),   -- corrections are new rows
  amount         numeric(12,2) not null check (amount > 0),
  method         text not null check (method in ('cash','mada','visa_mastercard','apple_pay','bank_transfer','deposit_applied','other')),
  external_ref   text,
  received_by    uuid default auth.uid(),
  paid_at        timestamptz not null default now(),
  foreign key (restaurant_id, check_id) references public.pos_checks (restaurant_id, id) on delete restrict
);
create or replace trigger payments_append_only before update or delete on public.payments
  for each row execute function app.forbid_change();

create table if not exists public.check_splits (
  id             uuid primary key default gen_random_uuid(),
  org_id         uuid not null,
  restaurant_id  uuid not null,
  check_id       uuid not null,
  split_no       smallint not null check (split_no > 0),
  payer_label    text,
  guest_id       uuid,
  amount         numeric(12,2) not null check (amount >= 0),
  constraint check_splits_uq unique (check_id, split_no),
  foreign key (org_id, restaurant_id)   references public.restaurants (org_id, id),
  foreign key (restaurant_id, check_id) references public.pos_checks (restaurant_id, id) on delete cascade,
  foreign key (org_id, guest_id)        references public.guests (org_id, id) on delete set null (guest_id)
);

create table if not exists public.comps (
  id             uuid primary key default gen_random_uuid(),
  restaurant_id  uuid not null,
  check_id       uuid not null,
  amount         numeric(12,2) not null check (amount > 0),
  reason         text not null check (length(btrim(reason)) >= 4),
  approved_by    uuid not null,                     -- auth user of the approving manager
  created_at     timestamptz not null default now(),
  foreign key (restaurant_id, check_id) references public.pos_checks (restaurant_id, id) on delete restrict
);
create or replace function app.comps_guard() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if not app.is_service() then
    if not app.has_role(new.restaurant_id, 'manager') then
      raise exception 'comps need a manager' using errcode = '42501';
    end if;
    new.approved_by := (select auth.uid());
  end if;
  return new;
end $$;
create or replace trigger comps_guard before insert on public.comps
  for each row execute function app.comps_guard();
create or replace trigger comps_append_only before update or delete on public.comps
  for each row execute function app.forbid_change();

-- ---------------------------------------------------------------------------
-- 7. ZATCA invoices: gap-free ICV and hash chain under a locked per-restaurant counter
-- ---------------------------------------------------------------------------
create table if not exists public.invoice_counters (
  restaurant_id         uuid primary key references public.restaurants (id) on delete restrict,
  last_icv              bigint not null default 0,
  -- ZATCA initial previous-invoice hash: base64 of the hex SHA-256 of "0"
  last_hash             text not null default replace(encode(convert_to(encode(sha256('0'::bytea), 'hex'), 'UTF8'), 'base64'), E'\n', ''),
  in_flight_invoice_id  uuid
);

create table if not exists public.invoices (
  id             uuid primary key default gen_random_uuid(),
  org_id         uuid not null,
  restaurant_id  uuid not null,
  check_id       uuid,
  invoice_type   text not null default 'simplified' check (invoice_type in ('simplified','standard')),
  icv            bigint not null check (icv > 0),
  invoice_uuid   uuid not null default gen_random_uuid(),
  previous_hash  text not null,
  invoice_hash   text,
  qr_payload     text,
  subtotal       numeric(12,2) not null,
  vat_amount     numeric(12,2) not null,
  total          numeric(12,2) not null,
  zatca_status   text not null default 'not_submitted'
                 check (zatca_status in ('not_submitted','reported','cleared','rejected')),
  issued_at      timestamptz not null default now(),
  finalized_at   timestamptz,
  constraint invoices_icv_uq unique (restaurant_id, icv),
  constraint invoices_total_ok check (total = subtotal + vat_amount),
  foreign key (org_id, restaurant_id)   references public.restaurants (org_id, id),
  foreign key (restaurant_id, check_id) references public.pos_checks (restaurant_id, id) on delete restrict
);

-- Issued invoices are immutable: only zatca_status changes, and hash/QR are set exactly once.
create or replace function app.invoices_protect() returns trigger
language plpgsql set search_path = '' as $$
begin
  if tg_op = 'DELETE' then raise exception 'invoices cannot be deleted' using errcode = '42501'; end if;
  if (to_jsonb(new) - array['zatca_status','invoice_hash','qr_payload','finalized_at'])
     is distinct from (to_jsonb(old) - array['zatca_status','invoice_hash','qr_payload','finalized_at'])
     or (old.invoice_hash is not null and new.invoice_hash is distinct from old.invoice_hash)
     or (old.qr_payload   is not null and new.qr_payload   is distinct from old.qr_payload) then
    raise exception 'issued invoices are immutable (only zatca_status may change)' using errcode = '42501';
  end if;
  return new;
end $$;
create or replace trigger invoices_protect before update or delete on public.invoices
  for each row execute function app.invoices_protect();

-- Step 1 (server only): take the next ICV and previous hash. One invoice in flight per restaurant.
create or replace function public.reserve_invoice(
  p_restaurant_id uuid, p_check_id uuid, p_invoice_type text, p_subtotal numeric, p_vat_amount numeric)
returns public.invoices language plpgsql security definer set search_path = '' as $$
declare c public.invoice_counters; inv public.invoices; v_org uuid;
begin
  select org_id into strict v_org from public.restaurants where id = p_restaurant_id;
  insert into public.invoice_counters (restaurant_id) values (p_restaurant_id) on conflict do nothing;
  select * into c from public.invoice_counters where restaurant_id = p_restaurant_id for update;
  if c.in_flight_invoice_id is not null then
    raise exception 'invoice % is waiting for its hash; finalize it before issuing the next', c.in_flight_invoice_id
      using errcode = '55P03';
  end if;
  insert into public.invoices (org_id, restaurant_id, check_id, invoice_type, icv, previous_hash,
                               subtotal, vat_amount, total)
  values (v_org, p_restaurant_id, p_check_id, p_invoice_type, c.last_icv + 1, c.last_hash,
          p_subtotal, p_vat_amount, p_subtotal + p_vat_amount)
  returning * into inv;
  update public.invoice_counters set last_icv = inv.icv, in_flight_invoice_id = inv.id
   where restaurant_id = p_restaurant_id;
  return inv;
end $$;

-- Step 2 (server only): store the signed hash + QR; the hash becomes the next invoice's previous hash.
create or replace function public.finalize_invoice(p_invoice_id uuid, p_invoice_hash text, p_qr_payload text)
returns public.invoices language plpgsql security definer set search_path = '' as $$
declare inv public.invoices; c public.invoice_counters;
begin
  select * into strict inv from public.invoices where id = p_invoice_id;
  select * into c from public.invoice_counters where restaurant_id = inv.restaurant_id for update;
  if c.in_flight_invoice_id is distinct from p_invoice_id then
    raise exception 'invoice % is not the one in flight', p_invoice_id using errcode = '55000';
  end if;
  if coalesce(btrim(p_invoice_hash), '') = '' then
    raise exception 'invoice hash is required' using errcode = '22023';
  end if;
  update public.invoices set invoice_hash = p_invoice_hash, qr_payload = p_qr_payload, finalized_at = now()
   where id = p_invoice_id returning * into inv;
  update public.invoice_counters set last_hash = p_invoice_hash, in_flight_invoice_id = null
   where restaurant_id = inv.restaurant_id;
  return inv;
end $$;
revoke all on function public.reserve_invoice(uuid, uuid, text, numeric, numeric),
                       public.finalize_invoice(uuid, text, text) from public, anon, authenticated;
grant execute on function public.reserve_invoice(uuid, uuid, text, numeric, numeric),
                          public.finalize_invoice(uuid, text, text) to service_role;

-- ---------------------------------------------------------------------------
-- 8. PDPL: consents (append-only history) and data-subject requests
-- ---------------------------------------------------------------------------
create table if not exists public.consents (
  id           uuid primary key default gen_random_uuid(),
  org_id       uuid not null,
  guest_id     uuid not null,
  purpose      text not null check (purpose in ('service','marketing_sms','marketing_email','health_data_allergy','feedback_request')),
  granted      boolean not null,
  source       text not null check (source in ('guest_app','web','phone','in_person','pos')),
  evidence     text,
  recorded_by  uuid default auth.uid(),
  recorded_at  timestamptz not null default now(),
  foreign key (org_id, guest_id) references public.guests (org_id, id) on delete cascade
);
create or replace trigger consents_append_only before update or delete on public.consents
  for each row execute function app.forbid_change();
-- Note: guest erasure (ON DELETE CASCADE from guests) still removes consent rows; the trigger blocks edits only.
create or replace function app.consents_before() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  select g.org_id into strict new.org_id from public.guests g where g.id = new.guest_id;
  return new;
end $$;
create or replace trigger consents_before before insert on public.consents
  for each row execute function app.consents_before();

create table if not exists public.data_requests (
  id            uuid primary key default gen_random_uuid(),
  org_id        uuid not null references public.organizations (id) on delete cascade,
  guest_id      uuid,
  kind          text not null check (kind in ('access','correction','deletion','objection')),
  status        text not null default 'received' check (status in ('received','in_progress','completed','rejected')),
  received_at   timestamptz not null default now(),
  due_at        timestamptz not null default now() + interval '30 days',   -- confirm the statutory period with counsel
  completed_at  timestamptz,
  notes         text,
  foreign key (org_id, guest_id) references public.guests (org_id, id) on delete set null (guest_id)
);

-- ---------------------------------------------------------------------------
-- 9. Daily covers by business date (refreshed by pg_cron / server)
-- ---------------------------------------------------------------------------
create table if not exists public.daily_covers (
  restaurant_id      uuid not null references public.restaurants (id) on delete cascade,
  service_period_id  uuid not null,
  business_date      date not null,
  reservations       int not null default 0,
  booked_covers      int not null default 0,
  seated_covers      int not null default 0,
  completed_covers   int not null default 0,
  no_shows           int not null default 0,
  cancellations      int not null default 0,
  refreshed_at       timestamptz not null default now(),
  primary key (restaurant_id, service_period_id, business_date),
  foreign key (restaurant_id, service_period_id) references public.service_periods (restaurant_id, id) on delete cascade
);

create or replace function public.refresh_daily_covers(p_restaurant_id uuid, p_business_date date)
returns int language plpgsql security definer set search_path = '' as $$
declare v_tz text; v_cut int; v_rows int;
begin
  select timezone, (settings ->> 'business_day_cutoff_hour')::int into strict v_tz, v_cut
    from public.restaurants where id = p_restaurant_id;
  delete from public.daily_covers where restaurant_id = p_restaurant_id and business_date = p_business_date;
  insert into public.daily_covers (restaurant_id, service_period_id, business_date, reservations, booked_covers,
                                   seated_covers, completed_covers, no_shows, cancellations, refreshed_at)
  select r.restaurant_id, r.service_period_id, p_business_date,
         count(*) filter (where r.status not in ('cancelled','no_show')),
         coalesce(sum(r.party_size) filter (where r.status not in ('cancelled','no_show')), 0),
         coalesce(sum(r.party_size) filter (where r.status = 'seated'), 0),
         coalesce(sum(r.party_size) filter (where r.status = 'completed'), 0),
         count(*) filter (where r.status = 'no_show'),
         count(*) filter (where r.status = 'cancelled'),
         now()
    from public.reservations r
   where r.restaurant_id = p_restaurant_id and r.service_period_id is not null
     -- index-friendly window, then the exact business-date test
     and r.starts_at >= (p_business_date::timestamp - interval '1 day') at time zone v_tz
     and r.starts_at <  (p_business_date::timestamp + interval '2 days') at time zone v_tz
     and app.business_date_at(r.starts_at, v_tz, v_cut) = p_business_date
   group by r.restaurant_id, r.service_period_id;
  get diagnostics v_rows = row_count;
  return v_rows;
end $$;
revoke all on function public.refresh_daily_covers(uuid, date) from public, anon, authenticated;
grant execute on function public.refresh_daily_covers(uuid, date) to service_role;

-- ---------------------------------------------------------------------------
-- 10. Audit triggers on money, allergens and consents
-- ---------------------------------------------------------------------------
create or replace trigger deposits_audit after insert or update or delete on public.deposits
  for each row execute function app.audit_row('status','amount','method','external_ref','waived_reason');
create or replace trigger guest_allergens_audit after insert or update or delete on public.guest_allergens
  for each row execute function app.audit_row('allergen_code','severity','epipen_carried','verified_by','notes');
create or replace trigger comps_audit after insert on public.comps
  for each row execute function app.audit_row();
create or replace trigger invoices_audit after insert or update on public.invoices
  for each row execute function app.audit_row('zatca_status','invoice_hash');
create or replace trigger deposit_policies_audit after update on public.deposit_policies
  for each row execute function app.audit_row('model','amount','min_party','refund_before_hours','forfeit_on_no_show','no_show_fee');

-- ---------------------------------------------------------------------------
-- 11. Indexes
-- ---------------------------------------------------------------------------
create index if not exists deposits_res_idx          on public.deposits (restaurant_id, reservation_id);
create index if not exists deposits_status_idx       on public.deposits (restaurant_id, status);
create index if not exists guest_allergens_guest_idx on public.guest_allergens (guest_id);
create index if not exists tse_res_idx               on public.table_session_events (reservation_id, occurred_at);
create index if not exists tse_rest_time_idx         on public.table_session_events (restaurant_id, occurred_at);
create index if not exists pos_checks_session_idx    on public.pos_checks (restaurant_id, table_session_id);
create index if not exists pos_checks_res_idx        on public.pos_checks (reservation_id);
create index if not exists payments_check_idx        on public.payments (restaurant_id, check_id);
create index if not exists comps_check_idx           on public.comps (restaurant_id, check_id);
create index if not exists invoices_check_idx        on public.invoices (restaurant_id, check_id);
create index if not exists consents_guest_idx        on public.consents (guest_id, purpose, recorded_at desc);
create index if not exists data_requests_org_idx     on public.data_requests (org_id, status, due_at);

-- ---------------------------------------------------------------------------
-- 12. RLS, grants and policies on every new table
-- ---------------------------------------------------------------------------
do $$
declare t text;
begin
  foreach t in array array['service_periods','deposit_policies','deposits','allergen_catalog','guest_allergens',
    'table_session_events','pos_checks','payments','check_splits','comps','invoice_counters','invoices',
    'consents','data_requests','daily_covers']
  loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on public.%I from anon', t);
  end loop;
end $$;
-- Server-written tables: clients read through policies, never write.
revoke insert, update, delete on public.allergen_catalog, public.pos_checks, public.invoices,
  public.daily_covers from authenticated;
revoke all on public.invoice_counters from authenticated;

-- Restaurant-scoped reference data: host+ reads, manager+ writes.
drop policy if exists service_periods_select on public.service_periods;
create policy service_periods_select on public.service_periods for select to authenticated
  using (restaurant_id in (select app.accessible_restaurant_ids('host')));
drop policy if exists service_periods_write on public.service_periods;
create policy service_periods_write on public.service_periods for all to authenticated
  using (restaurant_id in (select app.accessible_restaurant_ids('manager')))
  with check (restaurant_id in (select app.accessible_restaurant_ids('manager')));

drop policy if exists deposit_policies_select on public.deposit_policies;
create policy deposit_policies_select on public.deposit_policies for select to authenticated
  using (restaurant_id in (select app.accessible_restaurant_ids('host')));
drop policy if exists deposit_policies_write on public.deposit_policies;
create policy deposit_policies_write on public.deposit_policies for all to authenticated
  using (restaurant_id in (select app.accessible_restaurant_ids('manager')))
  with check (restaurant_id in (select app.accessible_restaurant_ids('manager')));

-- Deposits: host+ create and collect; manager-only status moves are enforced by trigger. No deletes.
drop policy if exists deposits_select on public.deposits;
create policy deposits_select on public.deposits for select to authenticated
  using (restaurant_id in (select app.accessible_restaurant_ids('host')));
drop policy if exists deposits_insert on public.deposits;
create policy deposits_insert on public.deposits for insert to authenticated
  with check (restaurant_id in (select app.accessible_restaurant_ids('host')));
drop policy if exists deposits_update on public.deposits;
create policy deposits_update on public.deposits for update to authenticated
  using (restaurant_id in (select app.accessible_restaurant_ids('host')))
  with check (restaurant_id in (select app.accessible_restaurant_ids('host')));

drop policy if exists allergen_catalog_select on public.allergen_catalog;
create policy allergen_catalog_select on public.allergen_catalog for select to authenticated using (true);

-- Guest allergens: same visibility as the guest; removal needs manager+ (safety).
drop policy if exists guest_allergens_select on public.guest_allergens;
create policy guest_allergens_select on public.guest_allergens for select to authenticated
  using (org_id in (select app.owned_org_ids()) or guest_id in (select app.linked_guest_ids()));
drop policy if exists guest_allergens_insert on public.guest_allergens;
create policy guest_allergens_insert on public.guest_allergens for insert to authenticated
  with check (org_id in (select app.owned_org_ids()) or guest_id in (select app.linked_guest_ids()));
drop policy if exists guest_allergens_update on public.guest_allergens;
create policy guest_allergens_update on public.guest_allergens for update to authenticated
  using (org_id in (select app.owned_org_ids()) or guest_id in (select app.linked_guest_ids()))
  with check (org_id in (select app.owned_org_ids()) or guest_id in (select app.linked_guest_ids()));
drop policy if exists guest_allergens_delete on public.guest_allergens;
create policy guest_allergens_delete on public.guest_allergens for delete to authenticated
  using (org_id in (select app.owned_org_ids())
         or guest_id in (select l.guest_id from public.guest_restaurant_links l
                         where l.restaurant_id in (select app.accessible_restaurant_ids('manager'))));

drop policy if exists tse_select on public.table_session_events;
create policy tse_select on public.table_session_events for select to authenticated
  using (restaurant_id in (select app.accessible_restaurant_ids('host')));
drop policy if exists tse_insert on public.table_session_events;
create policy tse_insert on public.table_session_events for insert to authenticated
  with check (restaurant_id in (select app.accessible_restaurant_ids('host')));

drop policy if exists pos_checks_select on public.pos_checks;
create policy pos_checks_select on public.pos_checks for select to authenticated
  using (restaurant_id in (select app.accessible_restaurant_ids('host')));

drop policy if exists payments_select on public.payments;
create policy payments_select on public.payments for select to authenticated
  using (restaurant_id in (select app.accessible_restaurant_ids('host')));
drop policy if exists payments_insert on public.payments;
create policy payments_insert on public.payments for insert to authenticated
  with check (restaurant_id in (select app.accessible_restaurant_ids('host')));

drop policy if exists check_splits_all on public.check_splits;
create policy check_splits_all on public.check_splits for all to authenticated
  using (restaurant_id in (select app.accessible_restaurant_ids('host')))
  with check (restaurant_id in (select app.accessible_restaurant_ids('host')));

drop policy if exists comps_select on public.comps;
create policy comps_select on public.comps for select to authenticated
  using (restaurant_id in (select app.accessible_restaurant_ids('host')));
drop policy if exists comps_insert on public.comps;
create policy comps_insert on public.comps for insert to authenticated
  with check (restaurant_id in (select app.accessible_restaurant_ids('manager')));

drop policy if exists invoices_select on public.invoices;
create policy invoices_select on public.invoices for select to authenticated
  using (restaurant_id in (select app.accessible_restaurant_ids('manager')));

drop policy if exists consents_select on public.consents;
create policy consents_select on public.consents for select to authenticated
  using (org_id in (select app.owned_org_ids()) or guest_id in (select app.linked_guest_ids()));
drop policy if exists consents_insert on public.consents;
create policy consents_insert on public.consents for insert to authenticated
  with check (org_id in (select app.owned_org_ids()) or guest_id in (select app.linked_guest_ids()));

drop policy if exists data_requests_owner on public.data_requests;
create policy data_requests_owner on public.data_requests for all to authenticated
  using (org_id in (select app.owned_org_ids())) with check (org_id in (select app.owned_org_ids()));

drop policy if exists daily_covers_select on public.daily_covers;
create policy daily_covers_select on public.daily_covers for select to authenticated
  using (restaurant_id in (select app.accessible_restaurant_ids('manager')));

commit;
