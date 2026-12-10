-- ============================================================================
-- TableVue · Migration 0007af · Guest token (QR + guest page) expiry and tokens for added guests
-- Runs after 0007ae. Idempotent. READY FOR QA, NOT LIVE.
-- Lead decisions (N3, 9-10 Dec):
--   Q1 One token per booking for the guest page and QR check-in. It ends when every scan of the
--      party is used (arrived_count reaches party_size: revoked 'arrived', unchanged since 0007b)
--      or at the end of the reservation's business day in the restaurant's timezone (the
--      business-day cutoff, default 04:00), whichever comes first.
--      settings.guest_link_ttl_hours is DEPRECATED: no longer read, kept for old configs.
--   Q2 Booking-level allowance, no per-guest tokens. When guests are added after (part of) the
--      party arrived (party_size > arrived_count), issue_guest_token mints a fresh token for the
--      same booking (status confirmed, arrived or seated). A booking keeps ONE active token
--      (guest_tokens_one_active, 0006), so the fresh link replaces the old one: the host sends it
--      to the added guests and to anyone in the party still to arrive. All scans count against
--      the same party_size.
--   Feedback links are a separate token type (scope feedback), built when Karim asks: not here.
-- ============================================================================
begin;

-- End of the business day that contains p_ts: (business date + 1) at the cutoff hour, local time.
create or replace function app.business_day_end(p_restaurant uuid, p_ts timestamptz) returns timestamptz
language sql stable security definer set search_path = '' as $$
  select ((app.business_date(p_restaurant, p_ts) + 1)::timestamp
          + make_interval(hours => coalesce((r.settings ->> 'business_day_cutoff_hour')::int, 4))) at time zone r.timezone
    from public.restaurants r where r.id = p_restaurant
$$;
revoke all on function app.business_day_end(uuid, timestamptz) from public, anon, authenticated;

-- Q1 + Q2
create or replace function public.issue_guest_token(p_reservation_id uuid)
returns text language plpgsql security definer set search_path = '' as $$
declare r public.reservations; v_token text; v_added boolean;
begin
  select * into r from public.reservations where id = p_reservation_id;
  if r.id is null or (not app.is_service() and not app.has_role(r.restaurant_id, 'host')) then
    raise exception 'reservation not found' using errcode = 'P0002';
  end if;
  v_added := r.status in ('arrived','seated') and r.arrived_count > 0 and r.party_size > r.arrived_count;
  if r.status <> 'confirmed' and not v_added then
    raise exception 'only confirmed bookings, or bookings with guests still to arrive, get a guest link' using errcode = '22023';
  end if;
  -- One active token per booking (guest_tokens_one_active): the fresh link replaces the old one.
  update public.reservation_guest_tokens set revoked_at = now(), revoke_reason = 'reissued'
   where reservation_id = r.id and revoked_at is null;
  v_token := rtrim(translate(encode(extensions.gen_random_bytes(16), 'base64'), '+/', '-_'), '=');
  insert into public.reservation_guest_tokens (token_hash, reservation_id, restaurant_id, created_by, expires_at)
  values (app.token_hash(v_token), r.id, r.restaurant_id, (select auth.uid()),
          app.business_day_end(r.restaurant_id, r.starts_at));
  return v_token;
end $$;

create or replace function app.reservations_guest_tokens_sync() returns trigger
language plpgsql security definer set search_path = '' as $$
declare v_reason text;
begin
  if new.status in ('cancelled','no_show','completed') and new.status is distinct from old.status then
    v_reason := new.status;
  elsif new.arrived_count > 0 and new.arrived_count >= new.party_size
        and (old.arrived_count < old.party_size or old.arrived_count = 0) then
    v_reason := 'arrived';
  elsif old.status = 'confirmed' and new.status in ('booked','pending') then
    v_reason := 'unconfirmed';
  elsif old.guest_id is not null and new.guest_id is null then
    v_reason := 'guest_erased';
  end if;
  if v_reason is not null then
    update public.reservation_guest_tokens set revoked_at = now(), revoke_reason = v_reason
     where reservation_id = new.id and revoked_at is null;
  elsif new.starts_at is distinct from old.starts_at then
    update public.reservation_guest_tokens set expires_at = app.business_day_end(new.restaurant_id, new.starts_at)
     where reservation_id = new.id and revoked_at is null;
  end if;
  return null;
end $$;

-- Existing live tokens move to the new rule.
update public.reservation_guest_tokens t set expires_at = app.business_day_end(r.restaurant_id, r.starts_at)
  from public.reservations r
 where r.id = t.reservation_id and t.revoked_at is null
   and t.expires_at is distinct from app.business_day_end(r.restaurant_id, r.starts_at);

commit;
