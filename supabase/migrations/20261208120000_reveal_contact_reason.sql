-- ============================================================================
-- TableVue · Migration 0007aa · reveal_guest_contact takes a reason code (lead, for Maya's iPad stub)
-- Runs after 0007z. Idempotent. READY FOR QA, NOT LIVE.
-- reveal_guest_contact(p_guest_id uuid, p_reason text) replaces the one-argument version (0007y).
-- p_reason: call_guest | confirm_booking | service_recovery | guest_request | data_request.
-- Returns {"result":"ok","phone":text|null,"email":text|null} for a manager of a restaurant
-- linked to the guest; {"result":"not_found"} for anyone else or an unknown guest (not an
-- error, so the DENIED audit row is kept). An invalid reason raises 22023 'invalid_reason_code'.
-- Every call is audited server-side (contact_reveal ACCESS / DENIED, with the reason, never the
-- values). The client-side log is UX only.
-- ============================================================================
begin;
drop function if exists public.reveal_guest_contact(uuid);
create or replace function public.reveal_guest_contact(p_guest_id uuid, p_reason text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare g public.guests; v_rest uuid;
begin
  if p_reason is null or p_reason not in ('call_guest','confirm_booking','service_recovery','guest_request','data_request') then
    raise exception 'invalid_reason_code' using errcode = '22023';
  end if;
  select * into g from public.guests where id = p_guest_id;
  select l.restaurant_id into v_rest from public.guest_restaurant_links l
   where l.guest_id = g.id and app.has_role(l.restaurant_id, 'manager') order by l.restaurant_id limit 1;
  if v_rest is null and g.created_at_restaurant_id is not null and app.has_role(g.created_at_restaurant_id, 'manager') then
    v_rest := g.created_at_restaurant_id;
  end if;
  if g.id is null or v_rest is null then
    insert into public.audit_log (org_id, restaurant_id, table_name, row_key, action, changes, actor_user_id)
    values (g.org_id, g.created_at_restaurant_id, 'contact_reveal', coalesce(p_guest_id::text, 'null'), 'DENIED',
            jsonb_build_object('reason', case when g.id is null then 'no_such_guest' else 'not_permitted' end,
                               'reason_code', p_reason), (select auth.uid()));
    return jsonb_build_object('result', 'not_found');
  end if;
  insert into public.audit_log (org_id, restaurant_id, table_name, row_key, action, changes, actor_user_id)
  values (g.org_id, v_rest, 'contact_reveal', g.id::text, 'ACCESS',
          jsonb_build_object('reason_code', p_reason, 'has_phone', g.phone_e164 is not null, 'has_email', g.email is not null),
          (select auth.uid()));
  return jsonb_build_object('result', 'ok', 'phone', g.phone_e164, 'email', g.email::text);
end $$;
revoke all on function public.reveal_guest_contact(uuid, text) from public, anon;
grant execute on function public.reveal_guest_contact(uuid, text) to authenticated;
commit;
