\set ON_ERROR_STOP 1
\pset tuples_only on
\pset format unaligned
insert into organizations (id,name,slug) values ('10000000-0000-0000-0000-000000000001','Kilo Group','kilo');
insert into restaurants (id,org_id,name,slug) values ('20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','Kilo Jeddah','kilo-jed');
insert into reservations (id,restaurant_id,party_size,starts_at,status) values
 ('60000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-00000000000a',4,now()-interval '3 hours','confirmed');
update reservations set status='seated' where id='60000000-0000-0000-0000-000000000001';
update reservations set status='completed' where id='60000000-0000-0000-0000-000000000001';
insert into pos_checks (id,org_id,restaurant_id,reservation_id,status,subtotal,vat_amount,total)
values ('90000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-00000000000a',
        '60000000-0000-0000-0000-000000000001','closed',400,60,460);
set role service_role;
create temp table k (v uuid); grant all on k to service_role;
insert into k select (public.reserve_invoice('20000000-0000-0000-0000-00000000000a','90000000-0000-0000-0000-000000000001','simplified',400,60)).id;
reset role;
update reservations set party_size = 5 where id='60000000-0000-0000-0000-000000000001';
select 'IL01 before finalize the size can still be corrected: ' || party_size from reservations where id='60000000-0000-0000-0000-000000000001';
set role service_role;
select 'IL02 invoice finalized: ' || ((public.finalize_invoice((select v from k),'HASH-IL','QR-IL')).finalized_at is not null);
do $$ begin update public.reservations set party_size = 6 where id='60000000-0000-0000-0000-000000000001'; raise exception 'IL03 FAIL';
exception when sqlstate '55000' then raise notice 'IL03 PASS service_role cannot change covers after finalize'; end $$;
reset role;
do $$ begin update reservations set party_size = 6 where id='60000000-0000-0000-0000-000000000001'; raise exception 'IL04 FAIL';
exception when sqlstate '55000' then raise notice 'IL04 PASS even the owner cannot change party_size after finalize'; end $$;
do $$ begin update reservations set no_show_count = 0 where id='60000000-0000-0000-0000-000000000001'; raise exception 'IL05 FAIL';
exception when sqlstate '55000' then raise notice 'IL05 PASS no_show_count frozen too'; end $$;
do $$ begin update reservations set arrived_count = 3 where id='60000000-0000-0000-0000-000000000001'; raise exception 'IL05b FAIL';
exception when sqlstate '55000' then raise notice 'IL05b PASS arrived_count frozen for the owner'; end $$;
set role service_role;
do $$ begin update public.reservations set arrived_count = 3 where id='60000000-0000-0000-0000-000000000001'; raise exception 'IL05c FAIL';
exception when sqlstate '55000' then raise notice 'IL05c PASS arrived_count frozen for service_role'; end $$;
reset role;
do $$ begin update reservations set status = 'seated' where id='60000000-0000-0000-0000-000000000001'; raise exception 'IL07 FAIL';
exception when sqlstate '55000' then raise notice 'IL07 PASS a finalized booking cannot be reopened (0007i)'; end $$;
update reservations set guest_request = 'Thank-you note sent' where id='60000000-0000-0000-0000-000000000001';
select 'IL06 other fields still editable: ' || (guest_request = 'Thank-you note sent') || ', covers ' || party_size || '/' || arrived_count || '/' || no_show_count
  from reservations where id='60000000-0000-0000-0000-000000000001';
