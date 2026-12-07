-- ============================================================================
-- TableVue · Migration 0007u · Dashboard search with masked phones and an audited reveal
-- Runs after 0007t. Idempotent. READY FOR QA, NOT LIVE.
-- Lead decisions (7 Dec): search by name, phone suffix, confirmation code or table label.
-- Hosts see the phone masked to its last 4 digits; only managers can reveal the full number,
-- through reveal_guest_phone(), which writes an ACCESS audit row (refusals: DENIED row).
-- ============================================================================
begin;

create or replace function app.mask_phone(p_phone text) returns text
language sql immutable set search_path = '' as $$
  select case when p_phone is null then null else '••••' || right(p_phone, 4) end
$$;

create or replace function public.search_reservations(
  p_restaurant_id uuid, p_query text, p_from date default null, p_to date default null)
returns table (reservation_id uuid, starts_at timestamptz, local_time text, business_date date,
               party_size int, status text, confirmation_code text, guest_name text,
               phone_masked text, table_labels text[], matched_on text)
language plpgsql stable security definer set search_path = '' as $$
declare rest public.restaurants; q text := btrim(coalesce(p_query, '')); v_digits text; v_from date; v_to date;
        v_name text;
begin
  if not app.has_role(p_restaurant_id, 'host') then raise exception 'not_found' using errcode = 'P0002'; end if;
  if length(q) < 2 then raise exception 'query must be at least 2 characters' using errcode = '22023'; end if;
  select * into strict rest from public.restaurants where id = p_restaurant_id;
  v_digits := regexp_replace(q, '[^0-9]', '', 'g');
  v_name := replace(replace(replace(q, chr(92), ''), '%', ''), '_', '');   -- LIKE wildcards are not search syntax
  v_from := coalesce(p_from, app.business_date(p_restaurant_id, now()));
  v_to   := coalesce(p_to, v_from);
  return query
  with base as (
    select r.*, coalesce(g.full_name, br.full_name) as gname, coalesce(g.phone_e164, br.phone_e164) as phone,
           array(select t.label from public.reservation_tables rt join public.tables t on t.id = rt.table_id
                  where rt.reservation_id = r.id and rt.is_active order by t.label) as labels
      from public.reservations r
      left join public.guests g on g.id = r.guest_id
      left join public.booking_requests br on br.reservation_id = r.id
     where r.restaurant_id = p_restaurant_id
       and app.business_date(p_restaurant_id, r.starts_at) between v_from and v_to
  )
  select b.id, b.starts_at, to_char(b.starts_at at time zone rest.timezone, 'HH24:MI'),
         app.business_date(p_restaurant_id, b.starts_at), b.party_size, b.status, b.confirmation_code,
         b.gname, app.mask_phone(b.phone), b.labels,
         case when upper(b.confirmation_code) = upper(q) then 'code'
              when length(v_digits) >= 4 and regexp_replace(coalesce(b.phone, ''), '[^0-9]', '', 'g') like '%' || v_digits then 'phone'
              when exists (select 1 from unnest(b.labels) l where upper(l) = upper(q)) then 'table'
              else 'name' end
    from base b
   where upper(b.confirmation_code) = upper(q)
      or (length(v_digits) >= 4 and regexp_replace(coalesce(b.phone, ''), '[^0-9]', '', 'g') like '%' || v_digits)
      or exists (select 1 from unnest(b.labels) l where upper(l) = upper(q))
      or (length(v_digits) = 0 and length(v_name) >= 2 and b.gname ilike '%' || v_name || '%')
   order by b.starts_at, b.id
   limit 50;
end $$;

-- Managers only; every reveal (and every refusal) is audited without the number.
create or replace function public.reveal_guest_phone(p_reservation_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare r public.reservations; v_phone text;
begin
  select * into r from public.reservations where id = p_reservation_id;
  if r.id is null or not app.has_role(r.restaurant_id, 'manager') then
    insert into public.audit_log (org_id, restaurant_id, table_name, row_key, action, changes, actor_user_id)
    values (r.org_id, r.restaurant_id, 'phone_reveal', coalesce(p_reservation_id::text, 'null'), 'DENIED',
            jsonb_build_object('reason', case when r.id is null then 'no_such_booking' else 'not_permitted' end),
            (select auth.uid()));
    return jsonb_build_object('result', 'not_found');
  end if;
  select coalesce(g.phone_e164, br.phone_e164) into v_phone
    from public.reservations x left join public.guests g on g.id = x.guest_id
    left join public.booking_requests br on br.reservation_id = x.id where x.id = r.id;
  insert into public.audit_log (org_id, restaurant_id, table_name, row_key, action, changes, actor_user_id)
  values (r.org_id, r.restaurant_id, 'phone_reveal', r.id::text, 'ACCESS',
          jsonb_build_object('has_phone', v_phone is not null), (select auth.uid()));
  return jsonb_build_object('result', 'ok', 'phone', v_phone);
end $$;

revoke all on function app.mask_phone(text) from public, anon, authenticated;
revoke all on function public.search_reservations(uuid, text, date, date), public.reveal_guest_phone(uuid) from public, anon;
grant execute on function public.search_reservations(uuid, text, date, date), public.reveal_guest_phone(uuid) to authenticated;

commit;
