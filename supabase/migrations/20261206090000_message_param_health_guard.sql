-- ============================================================================
-- UNREVIEWED DRAFT. Do not apply to staging or production.
-- TableVue · Migration 0008c (draft) · Message parameter VALUE guard (no health data in messages)
-- Runs after 20261129100000_messaging_consent_draft. Idempotent.
--
-- Why: 0008 allowlists parameter KEYS (D9), but nothing checks the VALUES. Rami F-3 showed the
-- client-side filter misses Arabic, conditions and simple evasions, so this server-side check is
-- the real control. Sources: ADR-0007 D9, PDPL review (Umair, 29 Nov), Tariq rulings 29 Nov
-- (allergen/condition lists, evasion normalisation, mixed-script refusal, guest_request containment).
--
-- A BEFORE INSERT trigger on message_outbox refuses (22023 'param_health_content') any row whose
-- string parameter values contain health/allergen wording (EN + AR, after normalisation), mix
-- Latin with Cyrillic/Greek in one token, or repeat text from the booking's guest_request.
-- It runs for every writer (queue_guest_message today, anything later), service_role included.
-- Error messages carry the reason code only, never the value.
--
-- OPEN: restaurant_name is caller-supplied in 0008; Tariq ruling (29 Nov) is that restaurant_* are
--       filled server-side only. Until 0008 does that, restaurant_name is still value-checked here,
--       so a restaurant called e.g. "Fish Market" will be refused (fails closed). Arabic word list
--       still needs the native review (Umair/Nour).
-- ============================================================================
begin;

-- Arabic normalisation: drop tashkeel/tatweel, unify alef forms, taa marbuta -> haa, alef maqsura -> yaa.
create or replace function app.tv_norm_ar(p text) returns text
language sql immutable set search_path = '' as $$
  select translate(regexp_replace(coalesce(p,''), '[ًٌٍَُِّْـ]', '', 'g'), 'أإآٱةى', 'ااااهي')
$$;

-- NFKC + lowercase + digit/symbol swaps (0->o 3->e 4->a 5->s 7->t 9->g @->a $->s; 1 -> p_one).
create or replace function app.tv_norm_text(p text, p_one text) returns text
language sql immutable set search_path = '' as $$
  select translate(translate(lower(normalize(coalesce(p,''), NFKC)), '034579@$', 'oeastgas'), '1', p_one)
$$;

-- Two passes on the normalised text:
--   1. words: EN whole words / AR whole tokens with clitic prefixes (short, ambiguous words only here);
--   2. collapsed: all separators removed, substring match on long unambiguous stems only
--      (catches p.e.a.n.u.t, pea-nut, "d i a b e t i c", "ح س ا س ي ة").
create or replace function app.tv_has_health_words(p text) returns boolean
language plpgsql immutable set search_path = '' as $$
declare
  en_words constant text := '\m(allerg\w*|anaphyla\w*|epi ?pens?|nuts?|peanuts?|tree ?nuts?|walnuts?|almonds?|cashews?|'
    'pistachios?|hazelnuts?|pecans?|macadamias?|gluten|coeliac|celiac|wheat|dairy|lactose|milk|eggs?|soy|soya|sesame|'
    'shellfish|shrimps?|prawns?|crustaceans?|lobsters?|crabs?|molluscs?|fish|mustard|celery|lupin|sulphites?|sulfites?|'
    'vegan|halal|diabet\w*|insulin|pregnan\w*|asthma\w*|inhaler)\M';
  en_stems constant text[] := array['allerg','anaphyla','epipen','peanut','treenut','walnut','almond','cashew','pistachio',
    'hazelnut','macadamia','gluten','coeliac','celiac','lactose','sesame','shellfish','shrimp','crustacean','diabet',
    'insulin','pregnan','asthma','inhaler','sulphite','sulfite'];
  ar_words constant text[] := array['حساسيه','حساسيات','مكسرات','فستق','لوز','كاجو','بندق','جوز','جلوتين','غلوتين','قمح',
    'حليب','البان','لاكتوز','بيض','صويا','سمسم','روبيان','ربيان','جمبري','محار','قشريات','سمك','خردل','كرفس',
    'سكري','انسولين','حامل','حمل','ربو','نباتي'];
  ar_phrases constant text[] := array['فول سوداني','عين الجمل','مرض السكر','داء السكري','قلم الابينفرين','حقنه الحساسيه'];
  ar_stems constant text[] := array['حساسيه','مكسرات','جلوتين','غلوتين','لاكتوز','روبيان','جمبري','قشريات','فولسوداني',
    'عينالجمل','انسولين','ابينفرين'];
  prefixes constant text[] := array['','ال','و','وال','ب','بال','لل','ف','فال'];
  one text; n text; c text; tok text; w text; pre text;
begin
  foreach one in array array['i','l'] loop
    n := app.tv_norm_ar(app.tv_norm_text(p, one));
    c := ' ' || regexp_replace(n, '[^[:alnum:]]+', ' ', 'g') || ' ';
    if c ~ en_words then return true; end if;
    foreach w in array ar_phrases loop
      if position(' ' || w || ' ' in c) > 0 then return true; end if;
    end loop;
    foreach tok in array regexp_split_to_array(trim(c), ' ') loop
      foreach w in array ar_words loop
        foreach pre in array prefixes loop
          if tok = pre || w then return true; end if;
        end loop;
      end loop;
    end loop;
    c := regexp_replace(n, '[^[:alnum:]]+', '', 'g');
    foreach w in array en_stems loop
      if position(w in c) > 0 then return true; end if;
    end loop;
    foreach w in array ar_stems loop
      if position(w in c) > 0 then return true; end if;
    end loop;
  end loop;
  return false;
end $$;

-- A token mixing Latin with Cyrillic or Greek (homoglyph evasion, e.g. Cyrillic "а" in "аllergy").
create or replace function app.tv_has_mixed_script(p text) returns boolean
language sql immutable set search_path = '' as $$
  select exists (
    select 1 from regexp_split_to_table(normalize(coalesce(p,''), NFKC), '[^[:alnum:]]+') tok
    where tok ~ '[A-Za-z]' and tok ~ '[Ѐ-ӿͰ-Ͽ]')
$$;

create or replace function app.message_outbox_param_guard() returns trigger
language plpgsql security definer set search_path = '' as $$
declare k text; v text; t text; req text; req_trim text;
begin
  select lower(trim(coalesce(r.guest_request,''))) into req_trim from public.reservations r where r.id = new.reservation_id;
  select lower(coalesce(r.guest_request,'') || ' ' || coalesce(r.guest_request_original,''))
    into req from public.reservations r where r.id = new.reservation_id;
  for k, v, t in select key, value #>> '{}', jsonb_typeof(value) from jsonb_each(new.params) loop
    if t not in ('string','number') then
      raise exception 'param_shape' using errcode = '22023';
    end if;
    if length(v) > 200 or v ~ '[\r\n\t]' then
      raise exception 'param_shape' using errcode = '22023';
    end if;
    if app.tv_has_health_words(v) or app.tv_has_mixed_script(v) then
      raise exception 'param_health_content' using errcode = '22023';
    end if;
    -- never repeat the guest's free-text request (it may carry health data):
    --   the value contains the whole request, or (for longer values, not restaurant_name) the request contains the value
    if length(coalesce(req_trim,'')) >= 4 and position(req_trim in lower(v)) > 0 then
      raise exception 'param_health_content' using errcode = '22023';
    end if;
    if k <> 'restaurant_name' and length(v) >= 12 and position(lower(v) in coalesce(req,'')) > 0 then
      raise exception 'param_health_content' using errcode = '22023';
    end if;
  end loop;
  return new;
end $$;

drop trigger if exists message_outbox_param_guard on public.message_outbox;
create trigger message_outbox_param_guard before insert or update of params on public.message_outbox
  for each row execute function app.message_outbox_param_guard();

revoke all on function app.tv_norm_ar(text), app.tv_norm_text(text,text), app.tv_has_health_words(text),
  app.tv_has_mixed_script(text), app.message_outbox_param_guard() from public, anon, authenticated;
commit;
