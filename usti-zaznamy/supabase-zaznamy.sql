-- Ústí – the replay website: replays uploaded by players.
-- Supabase → SQL Editor → New query → paste all of this → Run. Safe to run again: it keeps the replays already there.
-- It lives next to the game's ranking and Hearthward's table in the same project and does not touch them.
--
-- Nobody can read or write the tables directly. The page only gets these functions:
--   usti_rep_list()                 the newest and the best replays, without their files (anyone)
--   usti_rep_get(id)                the file of one replay, gzip in base64 (anyone)
--   usti_rep_mine()                 which replays this browser uploaded and which it liked (a browser with an anonymous login)
--   usti_rep_add(data, file)        a new replay; checked
--   usti_rep_like(id, on)           one like per browser
--   usti_rep_del(id)                takes away a replay that this browser uploaded

create table if not exists public.usti_replays (
  id bigint generated always as identity primary key,
  uid uuid references auth.users (id) on delete set null,
  name text not null check (char_length(name) between 1 and 20),
  title text check (char_length(title) <= 60),
  kind text not null,            -- the vehicle, as the game calls it
  heli text,
  stage text,                    -- a rally stage or the hill climb
  place text,                    -- the street where it starts
  build text,
  len numeric(6,1) not null,     -- seconds
  top int not null,              -- highest speed, km/h
  dist int not null,             -- metres
  trk int[] not null,            -- a few points of the route for the little picture: x1, y1, x2, y2 … in metres
  best boolean not null default false,   -- your choice: stays at the top
  hidden boolean not null default false, -- your choice: nobody sees it
  likes int not null default 0,
  at timestamptz not null default now(),
  hash text not null unique,     -- the same file only once
  file bytea not null
);
alter table public.usti_replays alter column file set storage external;  -- it is compressed already

create table if not exists public.usti_replay_likes (
  replay bigint not null references public.usti_replays (id) on delete cascade,
  uid uuid not null references auth.users (id) on delete cascade,
  at timestamptz not null default now(),
  primary key (replay, uid)
);
create index if not exists usti_replay_likes_uid on public.usti_replay_likes (uid);
create index if not exists usti_replays_uid on public.usti_replays (uid, at);

alter table public.usti_replays enable row level security;
alter table public.usti_replay_likes enable row level security;
revoke all on public.usti_replays, public.usti_replay_likes from anon, authenticated;

-- ---- a text as it is shown: no control or invisible characters, no brackets, at most p_max characters; null = not allowed ('' = empty)
create or replace function public.usti_rep_text(p_text text, p_max int) returns text
language plpgsql immutable set search_path = '' as $$
declare
  v text := coalesce(p_text, '');
  n text;
begin
  v := regexp_replace(v, '[\u0001-\u001f\u007f-\u009f\u200b-\u200f\u2028-\u202e\u2060-\u206f\ufeff<>"]', '', 'g');
  v := btrim(left(btrim(regexp_replace(v, '\s+', ' ', 'g')), p_max));
  -- (the same list as on the game's board: accents and look-alike digits folded away, then slurs)
  n := regexp_replace(translate(lower(v), 'áäčďéěíňóöřšťúůüýžąćęłńśźżàâçèêëîïôùûœ01345@$!ё', 'aacdeeinoorstuuuyzacelnszzaaceeeiiouuooieasasiе'), '[^a-zа-яіў]', '', 'g');
  if n ~ '(nigg|negr|faggot|fagot|retard|tranny|chink|kike|wetback|hitler|nazi|siegheil|heilhitler|kkk|buzna|buzerant|teplous|cigan|cikan|cigos|kanake|schwuchtel|maricon|sudaca|bougnoul|frocio|ciapat|czarnuch|пидор|пидар|педик|хохол|жид|чурк|хач|негр|нигер|нигг)'
     or v ~ '1488' or v ~* '(https?:|www\.|\.(com|cz|net|org|ru|io)\y)' then
    return null;
  end if;
  return v;
end $$;

-- ---- reading ---------------------------------------------------------------------------------------------------------------------
create or replace function public.usti_rep_list()
returns table (id bigint, name text, title text, kind text, heli text, stage text, place text, build text, len numeric, top int, dist int,
               trk int[], best boolean, likes int, at timestamptz, size int)
language sql stable security definer set search_path = '' as $$
  select r.id, r.name, r.title, r.kind, r.heli, r.stage, r.place, r.build, r.len, r.top, r.dist, r.trk, r.best, r.likes, r.at, octet_length(r.file)
  from public.usti_replays r
  where not r.hidden and (r.best
    or r.id in (select a.id from public.usti_replays a where not a.hidden order by a.at desc limit 150)
    or r.id in (select b.id from public.usti_replays b where not b.hidden order by b.likes desc, b.at desc limit 150))
  order by r.best desc, r.likes desc, r.at desc
$$;

create or replace function public.usti_rep_get(p_id bigint) returns text
language sql stable security definer set search_path = '' as $$
  select translate(encode(r.file, 'base64'), E'\n', '') from public.usti_replays r where r.id = p_id and not r.hidden
$$;

create or replace function public.usti_rep_mine() returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'mine',  coalesce((select jsonb_agg(r.id) from public.usti_replays r where r.uid = auth.uid()), '[]'::jsonb),
    'likes', coalesce((select jsonb_agg(l.replay) from public.usti_replay_likes l where l.uid = auth.uid()), '[]'::jsonb))
$$;

-- ---- a new replay ----------------------------------------------------------------------------------------------------------------
create or replace function public.usti_rep_add(p_data jsonb, p_file text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  me uuid := auth.uid();
  nm text := public.usti_rep_text(p_data->>'name', 20);
  ti text := public.usti_rep_text(p_data->>'title', 60);
  pl text := coalesce(public.usti_rep_text(p_data->>'place', 60), '');
  f bytea;
  h text;
  t int[];
  l numeric; v numeric; d numeric;
  new_id bigint;
begin
  if me is null then raise exception 'login needed' using errcode = '28000'; end if;
  if nm is null or nm = '' then raise exception 'usti: name' using errcode = 'P0001'; end if;
  if ti is null then raise exception 'usti: title' using errcode = 'P0001'; end if;

  -- the file: gzip, 200 bytes to 4 MB
  if p_file is null or length(p_file) > 5600000 then raise exception 'usti: big' using errcode = 'P0001'; end if;
  begin
    f := decode(p_file, 'base64');
  exception when others then raise exception 'usti: file' using errcode = 'P0001';
  end;
  if octet_length(f) > 4194304 then raise exception 'usti: big' using errcode = 'P0001'; end if;
  if octet_length(f) < 200 or substring(f from 1 for 3) <> '\x1f8b08'::bytea then raise exception 'usti: file' using errcode = 'P0001'; end if;

  -- what is shown in the list
  begin
    l := (p_data->>'len')::numeric; v := (p_data->>'top')::numeric; d := (p_data->>'dist')::numeric;
    select array_agg(q.e::int order by q.o) into t from jsonb_array_elements_text(p_data->'trk') with ordinality as q(e, o);
  exception when others then raise exception 'usti: file' using errcode = 'P0001';
  end;
  if l is null or v is null or d is null or t is null
     or not (l between 0.3 and 1600) or not (v between 0 and 700) or not (d between 0 and 200000)
     or cardinality(t) not between 2 and 160 or cardinality(t) % 2 <> 0
     or exists (select 1 from unnest(t) as x where x is null or abs(x) > 20000)
     or coalesce(p_data->>'kind', '') !~ '^[a-z0-9]{1,14}$'
     or coalesce(p_data->>'heli', 'bell') not in ('bell', 'ec135', 'b412')
     or coalesce(p_data->>'stage', '1') !~ '^(v2-[0-9]{1,2}~?|hc-telnice-1|[0-9]{1,6})$'
     or coalesce(p_data->>'build', '') !~ '^[0-9.]{0,12}$' then
    raise exception 'usti: file' using errcode = 'P0001';
  end if;

  -- no flood: 12 a day and 60 altogether from one browser; 250 MB altogether, so the free database (500 MB) never fills up
  perform pg_advisory_xact_lock(hashtextextended('usti_replays', 0));
  if (select count(*) from public.usti_replays r where r.uid = me and r.at > now() - interval '1 day') >= 12
     or (select count(*) from public.usti_replays r where r.uid = me) >= 60 then
    raise exception 'usti: many' using errcode = 'P0001';
  end if;
  if (select coalesce(sum(octet_length(r.file)), 0) from public.usti_replays r) + octet_length(f) > 262144000 then
    raise exception 'usti: full' using errcode = 'P0001';
  end if;
  h := encode(sha256(f), 'hex');
  if exists (select 1 from public.usti_replays r where r.hash = h) then raise exception 'usti: twice' using errcode = 'P0001'; end if;

  insert into public.usti_replays (uid, name, title, kind, heli, stage, place, build, len, top, dist, trk, hash, file)
  values (me, nm, nullif(ti, ''), p_data->>'kind', p_data->>'heli', p_data->>'stage', nullif(pl, ''), p_data->>'build', round(l, 1), round(v), round(d), t, h, f)
  returning id into new_id;
  return jsonb_build_object('id', new_id, 'name', nm);
end $$;

-- ---- likes and taking an own replay away -----------------------------------------------------------------------------------------
create or replace function public.usti_rep_like(p_id bigint, p_on boolean) returns int
language plpgsql security definer set search_path = '' as $$
declare
  me uuid := auth.uid();
  n int;
begin
  if me is null then raise exception 'login needed' using errcode = '28000'; end if;
  perform 1 from public.usti_replays r where r.id = p_id and not r.hidden for update;
  if not found then raise exception 'usti: gone' using errcode = 'P0001'; end if;
  if p_on then
    insert into public.usti_replay_likes (replay, uid) values (p_id, me) on conflict do nothing;
  else
    delete from public.usti_replay_likes k where k.replay = p_id and k.uid = me;
  end if;
  select count(*) into n from public.usti_replay_likes k where k.replay = p_id;
  update public.usti_replays r set likes = n where r.id = p_id;
  return n;
end $$;

create or replace function public.usti_rep_del(p_id bigint) returns boolean
language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is null then raise exception 'login needed' using errcode = '28000'; end if;
  delete from public.usti_replays r where r.id = p_id and r.uid = auth.uid();
  return found;
end $$;

revoke all on function public.usti_rep_text(text, int) from public, anon, authenticated;
revoke all on function public.usti_rep_list() from public;
revoke all on function public.usti_rep_get(bigint) from public;
revoke all on function public.usti_rep_mine() from public, anon;
revoke all on function public.usti_rep_add(jsonb, text) from public, anon;
revoke all on function public.usti_rep_like(bigint, boolean) from public, anon;
revoke all on function public.usti_rep_del(bigint) from public, anon;
grant execute on function public.usti_rep_list() to anon, authenticated;
grant execute on function public.usti_rep_get(bigint) to anon, authenticated;
grant execute on function public.usti_rep_mine() to authenticated;
grant execute on function public.usti_rep_add(jsonb, text) to authenticated;
grant execute on function public.usti_rep_like(bigint, boolean) to authenticated;
grant execute on function public.usti_rep_del(bigint) to authenticated;

-- ---- it tries itself out: a made-up player uploads good and bad replays, then all of it is undone --------------------------------
do $$
declare
  u uuid := gen_random_uuid();
  w uuid := gen_random_uuid();
  good jsonb := '{"name":"  Test   Řidič ","title":"Skok v Telnici","kind":"enduro","heli":null,"stage":null,"place":"Telnice","build":"0.53.03","len":15.04,"top":96,"dist":312,"trk":[0,0,10,-20]}';
  f text := encode('\x1f8b08'::bytea || decode(repeat('ab', 400), 'hex'), 'base64');
  b jsonb;
  r jsonb;
  i bigint;
  ok boolean;
begin
  begin
    insert into auth.users (id) values (u), (w);
    perform set_config('request.jwt.claims', json_build_object('sub', u, 'role', 'authenticated')::text, true);
    perform set_config('request.jwt.claim.sub', u::text, true);
    if auth.uid() is distinct from u then raise exception 'test: login'; end if;
    r := public.usti_rep_add(good, f);
    i := (r->>'id')::bigint;
    if r->>'name' <> 'Test Řidič' then raise exception 'test: name %', r; end if;
    if not exists (select 1 from public.usti_rep_list() q where q.id = i and q.top = 96 and q.len = 15.0 and q.trk = array[0,0,10,-20]) then raise exception 'test: list'; end if;
    if decode(public.usti_rep_get(i), 'base64') <> decode(f, 'base64') then raise exception 'test: file comes back different'; end if;
    if not (public.usti_rep_mine()->'mine') @> to_jsonb(i) then raise exception 'test: mine'; end if;
    -- the same file again, and bad ones
    foreach b in array array[good, good || '{"name":"<>"}', good || '{"name":"h1tler"}', good || '{"title":"www.neco.cz"}', good || '{"kind":"a<b"}', good || '{"trk":[1]}',
                             good || '{"trk":["x","y"]}', good || '{"top":9999}', good || '{"len":null}', good || '{"stage":"x"}'] loop
      ok := false;
      begin
        perform public.usti_rep_add(b, case when b = good then f else encode('\x1f8b08'::bytea || decode(repeat('cd', 400), 'hex'), 'base64') end);
      exception when sqlstate 'P0001' then ok := true;
      end;
      if not ok then raise exception 'test: took a bad replay %', b; end if;
    end loop;
    ok := false;
    begin
      perform public.usti_rep_add(good, encode(decode(repeat('ab', 400), 'hex'), 'base64'));
    exception when sqlstate 'P0001' then ok := true;
    end;
    if not ok then raise exception 'test: took a file that is not gzip'; end if;
    -- somebody else likes it twice (counts once), cannot delete it; the owner can
    perform set_config('request.jwt.claims', json_build_object('sub', w, 'role', 'authenticated')::text, true);
    perform set_config('request.jwt.claim.sub', w::text, true);
    perform public.usti_rep_like(i, true);
    if public.usti_rep_like(i, true) <> 1 then raise exception 'test: likes'; end if;
    if public.usti_rep_like(i, false) <> 0 then raise exception 'test: like taken back'; end if;
    if public.usti_rep_del(i) then raise exception 'test: deleted by somebody else'; end if;
    perform set_config('request.jwt.claims', json_build_object('sub', u, 'role', 'authenticated')::text, true);
    perform set_config('request.jwt.claim.sub', u::text, true);
    if not public.usti_rep_del(i) then raise exception 'test: own one not deleted'; end if;
    raise exception 'undo' using errcode = 'P0777';
  exception when sqlstate 'P0777' then null;  -- everything above is undone here
  end;
end $$;

notify pgrst, 'reload schema';
select 'Hotovo – web se záznamy je připravený' as vysledek, count(*) as záznamů, coalesce(round(sum(octet_length(file)) / 1048576.0, 1), 0) as megabajtů from public.usti_replays;

-- Later, in a new query (the number is at the end of the replay's link, …/zaznamy/#12):
--   to the top of the page:   update public.usti_replays set best = true where id = 12;
--   out of sight:             update public.usti_replays set hidden = true where id = 12;
--   gone for good:            delete from public.usti_replays where id = 12;
