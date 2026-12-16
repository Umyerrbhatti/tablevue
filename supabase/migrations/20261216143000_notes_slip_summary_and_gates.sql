-- ============================================================================
-- TableVue · Migration 0007r2 · Notes slips: summary-only storage, 30-day guestless purge (S-a),
-- counsel gate on the consent wording. Umair's decisions (9 Dec). RENUMBERED 16 Dec (was 20261210130000). Runs after 0007r.
-- Idempotent. READY FOR QA, NOT LIVE. 0007r (a1f5001) is unchanged.
--   N1 Viewers (option B): past slip records are viewable by managers and floor managers.
--      TEMPORARY: "floor manager" maps to the existing manager role (app.can_view_notes_slip_records,
--      0007r). No new role without Umair's approval.
--      !! OPEN ITEM for Tariq and Umair: confirm the floor-manager mapping or approve a role.
--   N2 Summary only (option B, until counsel decides otherwise): the STORED slip record keeps a
--      summary per seat (allergen code and name EN/AR, severity, EpiPen) and never the free-text
--      note. The printed slip still carries the full text: the print agent's get_notes_slip builds
--      it at print time from the booking's health notes (which keep their own 30-day purge) and
--      nothing extra is stored. Older records keep what they hold until erasure/purge.
--   N3 30-day rule (S-a): for bookings with NO guest record, slip content is replaced by the
--      content-free stub {"expired": true} 30 days after the booking ends (as booking notes).
--      Slips of bookings WITH a guest record keep the summary until the guest is erased (0007r R2;
--      S-b is a legal question with counsel and is unchanged here).
--   N4 Counsel gate: no slip prints until counsel has approved the consent wording in English and
--      Arabic. app.legal_gates('slip_consent_wording') must be approved (service_role sets it,
--      recording who and when); until then enqueue_notes_slip refuses with 'legal_gate'.
-- ============================================================================
begin;

-- N4
create table if not exists public.legal_gates (
  gate         text primary key check (gate ~ '^[a-z_]{3,60}$'),
  description  text not null,
  approved_at  timestamptz,
  approved_by  text,
  check ((approved_at is null) = (approved_by is null))
);
alter table public.legal_gates enable row level security;
revoke all on public.legal_gates from public, anon, authenticated;
insert into public.legal_gates (gate, description) values
 ('slip_consent_wording', 'Counsel has approved the health-note consent wording (EN and AR) that covers printed notes slips')
on conflict (gate) do nothing;
create or replace function app.legal_gate_open(p_gate text) returns boolean
language sql stable security definer set search_path = '' as $$
  select coalesce((select approved_at is not null from public.legal_gates where gate = p_gate), false)
$$;
revoke all on function app.legal_gate_open(text) from public, anon, authenticated;

-- N1 (unchanged rule, documented here as the temporary floor-manager mapping)
create or replace function app.can_view_notes_slip_records(p_restaurant_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  -- TEMPORARY: floor manager = manager (open item for Tariq and Umair).
  select app.is_service() or app.has_role(p_restaurant_id, 'manager')
$$;
revoke all on function app.can_view_notes_slip_records(uuid) from public, anon, authenticated;

-- Printed content (full) is built here, for the agent only.
create or replace function app.notes_slip_content(p_reservation_id uuid, p_full boolean) returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'tables', coalesce((select jsonb_agg(t.label order by t.label)
                          from public.reservation_tables rt join public.tables t on t.id = rt.table_id
                         where rt.reservation_id = r.id and rt.is_active), '[]'::jsonb),
    'date',  to_char(r.starts_at at time zone rs.timezone, 'YYYY-MM-DD'),
    'time',  to_char(r.starts_at at time zone rs.timezone, 'HH24:MI'),
    'notes', (select jsonb_agg(jsonb_build_object(
                       'seat', h.seat_label, 'allergen_code', h.allergen_code, 'allergen', a.name_en,
                       'allergen_ar', a.name_ar, 'severity', h.severity, 'epipen', h.epipen)
                     || case when p_full then jsonb_build_object('note', h.note) else '{}'::jsonb end
                     order by h.seat_label)
                from app.printable_health_notes(r.id) h
                left join public.allergen_catalog a on a.code = h.allergen_code))
    from public.reservations r join public.restaurants rs on rs.id = r.restaurant_id
   where r.id = p_reservation_id
$$;
revoke all on function app.notes_slip_content(uuid, boolean) from public, anon, authenticated;

-- N2 + N4
create or replace function public.enqueue_notes_slip(
  p_reservation_id uuid, p_printer_id text, p_agent_id uuid default null)
returns uuid language plpgsql security definer set search_path = '' as $$
declare r public.reservations; v_org uuid; v_n int; v_job uuid; v_rec uuid;
begin
  select * into r from public.reservations where id = p_reservation_id;
  if r.id is null or not app.has_role(r.restaurant_id, 'host') then
    raise exception 'not_found' using errcode = 'P0002';
  end if;
  if not app.legal_gate_open('slip_consent_wording') then
    raise exception 'legal_gate: notes slips are disabled until counsel approves the consent wording (EN/AR)'
      using errcode = '42501';
  end if;
  if r.status in ('completed','cancelled','no_show') then
    raise exception 'booking is closed' using errcode = '22023';
  end if;
  select count(*) into v_n from app.printable_health_notes(r.id);
  if v_n = 0 then
    raise exception 'no printable health notes for this booking' using errcode = '22023';
  end if;
  select org_id into strict v_org from public.restaurants where id = r.restaurant_id;
  insert into public.print_jobs (org_id, restaurant_id, agent_id, printer_id, kind, payload, reservation_id, created_by)
  values (v_org, r.restaurant_id, p_agent_id, p_printer_id, 'notes_slip', '{}', r.id, (select auth.uid()))
  returning id into v_job;
  insert into public.notes_slip_records (org_id, restaurant_id, reservation_id, guest_id, print_job_id,
                                         content, note_count, created_by)
  values (v_org, r.restaurant_id, r.id, r.guest_id, v_job, app.notes_slip_content(r.id, false), v_n, (select auth.uid()))
  returning id into v_rec;
  insert into public.audit_log (org_id, restaurant_id, table_name, row_key, action, changes, actor_user_id)
  values (v_org, r.restaurant_id, 'notes_slip_records', v_rec::text, 'INSERT',
          jsonb_build_object('reservation_id', r.id, 'print_job_id', v_job, 'note_count', v_n),
          (select auth.uid()));
  return v_job;
end $$;

-- N2: the agent prints the full text, built at print time, never stored.
create or replace function public.get_notes_slip(p_job_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_agent public.agents; v_res uuid;
begin
  v_agent := app.current_agent();
  if v_agent.id is null or v_agent.kind <> 'print' then
    raise exception 'not an active print agent' using errcode = '42501';
  end if;
  select s.reservation_id into v_res
    from public.print_jobs j join public.notes_slip_records s on s.print_job_id = j.id
   where j.id = p_job_id and j.kind = 'notes_slip' and j.status = 'claimed' and j.claimed_by = v_agent.id;
  if v_res is null then
    raise exception 'job % is not a notes slip claimed by this agent', p_job_id using errcode = 'P0002';
  end if;
  return app.notes_slip_content(v_res, true);
end $$;

-- N3 (S-a): booking notes as before; guestless slip content replaced by the stub after 30 days.
create or replace function app.purge_health_notes() returns int
language plpgsql security definer set search_path = '' as $$
declare v_n int; v_s int;
begin
  perform set_config('app.health_purge', 'on', true);
  update public.reservation_health_notes h
     set allergen_code = null, severity = null, epipen = null, note = null, purged_at = now()
    from public.reservations r
   where r.id = h.reservation_id and h.purged_at is null and r.ends_at < now() - interval '30 days';
  get diagnostics v_n = row_count;
  update public.notes_slip_records s
     set content = '{"expired": true}'::jsonb, content_purged_at = now()
    from public.reservations r
   where r.id = s.reservation_id and s.guest_id is null and s.content_purged_at is null
     and r.ends_at < now() - interval '30 days';
  get diagnostics v_s = row_count;
  perform set_config('app.health_purge', '', true);
  return v_n + v_s;
end $$;
revoke all on function app.purge_health_notes() from public, anon, authenticated;
grant execute on function app.purge_health_notes() to service_role;

commit;
