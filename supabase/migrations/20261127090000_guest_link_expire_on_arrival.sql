-- ============================================================================
-- TableVue · Migration 0006.1 · Guest link (QR) expires once the party has arrived
-- Target: Supabase, PostgreSQL 15+. Runs after 0006. Idempotent. Behaviour change (Umair, 27 Nov).
--
-- Before: the guest link stayed valid until booking end + guest_link_ttl_hours.
-- After:  the link is revoked (reason 'arrived') as soon as the reservation reaches arrived,
--         seated or completed, whether by QR check-in or by the host changing the status.
--   * Guest page (get_guest_reservation) returns null after arrival: the Edge Function shows
--     "link expired / you are checked in".
--   * A host re-scanning the same QR still gets already_arrived / seated / completed (not
--     not_found), so the door does not look like a bad code.
--   * A link can only be reissued for a confirmed booking (unchanged), so it cannot be revived.
-- "All guests arrived" = reservation status 'arrived'. Partial-party arrival is not modelled.
-- Status contract unchanged.
-- ============================================================================
begin;

create or replace function app.reservations_guest_tokens_sync() returns trigger
language plpgsql security definer set search_path = '' as $$
declare v_reason text;
begin
  if new.status in ('cancelled','no_show') and new.status is distinct from old.status then
    v_reason := new.status;
  elsif new.status in ('arrived','seated','completed')
        and old.status not in ('arrived','seated','completed') then
    v_reason := 'arrived';
  elsif old.status = 'confirmed' and new.status in ('booked','pending') then
    v_reason := 'unconfirmed';
  elsif old.guest_id is not null and new.guest_id is null then
    v_reason := 'guest_erased';
  end if;
  if v_reason is not null then
    update public.reservation_guest_tokens set revoked_at = now(), revoke_reason = v_reason
     where reservation_id = new.id and revoked_at is null;
  elsif new.ends_at is distinct from old.ends_at then
    update public.reservation_guest_tokens set expires_at = new.ends_at + app.guest_link_ttl(new.restaurant_id)
     where reservation_id = new.id and revoked_at is null;
  end if;
  return null;
end $$;

-- Check-in: accept an active link, or one revoked only because the party arrived (re-scan).
create or replace function public.check_in_by_token(p_restaurant_id uuid, p_token text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare t public.reservation_guest_tokens; r public.reservations; v_result text; v_tables text[]; v_first text;
begin
  if not app.has_role(p_restaurant_id, 'host') then
    raise exception 'no access to restaurant' using errcode = '42501';
  end if;
  perform app.rate_limit('checkin:' || coalesce((select auth.uid())::text, 'service'), 30, interval '1 minute');

  select * into t from public.reservation_guest_tokens
   where token_hash = app.token_hash(p_token) and expires_at > now()
     and restaurant_id = p_restaurant_id
     and (revoked_at is null or revoke_reason = 'arrived');
  if t.token_hash is null then return jsonb_build_object('result', 'not_found'); end if;

  select * into r from public.reservations where id = t.reservation_id for update;
  if r.status in ('cancelled','no_show') then return jsonb_build_object('result', 'not_found'); end if;

  update public.reservation_guest_tokens set last_used_at = now(), use_count = use_count + 1
   where token_hash = t.token_hash;

  -- Date check applies only to a first scan; a party already in (link revoked on arrival)
  -- re-scanned after the business-day cutoff still gets its status, not wrong_day (QA Y1).
  if t.revoked_at is null
     and app.business_date(r.restaurant_id, r.starts_at) <> app.business_date(r.restaurant_id, now()) then
    return jsonb_build_object('result', 'wrong_day',
      'booking_date', app.business_date(r.restaurant_id, r.starts_at));
  end if;

  v_result := case r.status when 'confirmed' then 'arrived' when 'arrived' then 'already_arrived'
                            when 'seated' then 'seated' when 'completed' then 'completed'
                            else 'not_confirmed' end;
  if v_result = 'arrived' and t.revoked_at is null then
    update public.reservations set status = 'arrived' where id = r.id and status = 'confirmed';
  elsif v_result = 'arrived' then
    v_result := 'not_confirmed';   -- arrival was undone by staff; a fresh link is needed
  end if;

  select array_agg(tb.label order by tb.label) into v_tables
    from public.reservation_tables rt join public.tables tb on tb.id = rt.table_id
   where rt.reservation_id = r.id and rt.is_active;
  select split_part(g.full_name, ' ', 1) into v_first from public.guests g where g.id = r.guest_id;
  return jsonb_build_object('result', v_result, 'reservation_id', r.id, 'guest_first', v_first,
                            'party_size', r.party_size, 'tables', coalesce(to_jsonb(v_tables), '[]'::jsonb));
end $$;

revoke all on function public.check_in_by_token(uuid, text) from public, anon;
grant execute on function public.check_in_by_token(uuid, text) to authenticated, service_role;

commit;
