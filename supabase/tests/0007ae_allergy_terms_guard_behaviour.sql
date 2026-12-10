\set ON_ERROR_STOP 1
\pset tuples_only on
\pset format unaligned
-- 0007ae: allergy_terms patterns are length-capped, must compile, no back-references.
create or replace function pg_temp.chk(id text, got text, want text) returns text language sql as $$
  select 'NOTICE ' || id || case when got = want then ' PASS' else ' FAIL got: ' || coalesce(got,'<null>') end $$;
create or replace function pg_temp.ins(p text) returns text language plpgsql as $$
begin insert into public.allergy_terms (org_id, pattern, language) values (null, p, 'en'); return 'ok';
exception when others then return sqlstate || ' ' || split_part(sqlerrm, ':', 1); end $$;
select pg_temp.chk('AT01 a normal pattern is accepted', pg_temp.ins('\mzzqterm'), 'ok');
select pg_temp.chk('AT02 a pattern that does not compile is refused', pg_temp.ins('(unclosed'), '22023 invalid_pattern');
select pg_temp.chk('AT03 an over-long pattern is refused', pg_temp.ins(repeat('a', 121)), '22023 invalid_pattern');
select pg_temp.chk('AT04 an empty pattern is refused', pg_temp.ins(''), '22023 invalid_pattern');
select pg_temp.chk('AT05 a back-reference is refused', pg_temp.ins('(nut)\1'), '22023 invalid_pattern');
do $$ begin update public.allergy_terms set pattern = '[bad' where pattern = '\mzzqterm'; raise notice 'AT07 FAIL';
exception when sqlstate '22023' then raise notice 'AT07 PASS an UPDATE to a broken pattern is refused'; end $$;
select pg_temp.chk('AT08 all shipped patterns pass the rule',
  (select count(*)::text from public.allergy_terms where length(pattern) not between 1 and 120 or pattern ~ '\\[1-9]'), '0');
select pg_temp.chk('AT09 matcher still flags with the new term', app.request_is_health(null, 'No zzqterm please')::text, 'true');
