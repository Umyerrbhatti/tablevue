-- ============================================================================
-- TableVue · Migration 0007y · Guest contact columns closed to direct client reads (Rami, SR1)
-- Runs after 0007x. Idempotent. READY FOR QA, NOT LIVE.
-- SR1: hosts see masked phones only; full numbers only for managers through an audited reveal.
-- The RPCs were masked but the table was not: RLS SELECT on guests included phone_e164 and email,
-- so any client (or a modified iPad build) could read them with a plain select.
--   G1 SELECT on guests becomes column-level for authenticated: every column except phone_e164
--      and email. RLS still decides the rows.
--   G2 Generated, non-sensitive stand-ins clients may read: phone_last4 and has_email.
--   G3 reveal_guest_contact(guest): managers only (a manager at any restaurant linked to the
--      guest), returns phone and email, audited ACCESS / DENIED without the values. The
--      reservation-scoped reveal_guest_phone (0007u) is unchanged.
-- Readers of guests.phone_e164 checked: upsert_guest, booking request match/link, the blacklist
-- guard, search_reservations, get_reservation_details and reveal_guest_phone are all SECURITY
-- DEFINER (owner privileges) and are unaffected. Clients keep column UPDATE on phone_e164/email
-- (host edits), but cannot read them back or filter on them.
-- ============================================================================
begin;

alter table public.guests add column if not exists phone_last4 text
  generated always as (right(phone_e164, 4)) stored;
alter table public.guests add column if not exists has_email boolean
  generated always as (email is not null) stored;

revoke select on public.guests from authenticated;
grant select (id, org_id, full_name, phone_last4, has_email, created_at_restaurant_id, avg_rating, review_count,
              marketing_opt_in_at, deleted_at, created_at, updated_at) on public.guests to authenticated;

create or replace function public.reveal_guest_contact(p_guest_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare g public.guests; v_rest uuid;
begin
  select * into g from public.guests where id = p_guest_id;
  select l.restaurant_id into v_rest from public.guest_restaurant_links l
   where l.guest_id = g.id and app.has_role(l.restaurant_id, 'manager') order by l.restaurant_id limit 1;
  if v_rest is null and g.created_at_restaurant_id is not null and app.has_role(g.created_at_restaurant_id, 'manager') then
    v_rest := g.created_at_restaurant_id;
  end if;
  if g.id is null or v_rest is null then
    insert into public.audit_log (org_id, restaurant_id, table_name, row_key, action, changes, actor_user_id)
    values (g.org_id, g.created_at_restaurant_id, 'contact_reveal', coalesce(p_guest_id::text, 'null'), 'DENIED',
            jsonb_build_object('reason', case when g.id is null then 'no_such_guest' else 'not_permitted' end),
            (select auth.uid()));
    return jsonb_build_object('result', 'not_found');
  end if;
  insert into public.audit_log (org_id, restaurant_id, table_name, row_key, action, changes, actor_user_id)
  values (g.org_id, v_rest, 'contact_reveal', g.id::text, 'ACCESS',
          jsonb_build_object('has_phone', g.phone_e164 is not null, 'has_email', g.email is not null), (select auth.uid()));
  return jsonb_build_object('result', 'ok', 'phone', g.phone_e164, 'email', g.email::text);
end $$;
revoke all on function public.reveal_guest_contact(uuid) from public, anon;
grant execute on function public.reveal_guest_contact(uuid) to authenticated;

commit;
