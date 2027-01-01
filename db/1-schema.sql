-- Liegestütz-Gruppenspiel. Kein direkter Tabellenzugriff: alles läuft über die lp_-Funktionen.
-- Der Spieler-Schlüssel (token) ersetzt ein Login, gespeichert wird nur sein Hash.
create table public.lp_groups (
  id bigint generated always as identity primary key,
  code text not null unique,
  name text not null check (char_length(name) between 1 and 40),
  start_goal int not null check (start_goal between 1 and 500),
  start_day date not null,
  end_day date not null,
  pot_url text not null default '' check (pot_url = '' or (char_length(pot_url) < 300 and pot_url ~ '^https://[A-Za-z0-9.-]+(/[^[:space:]]*)?$')),
  created_at timestamptz not null default now()
);
create table public.lp_players (
  id bigint generated always as identity primary key,
  group_id bigint not null references public.lp_groups on delete cascade,
  token_hash text not null unique,
  name text not null check (char_length(name) between 1 and 20),
  avatar text not null check (avatar = '' or (char_length(avatar) < 60000 and avatar ~ '^data:image/jpeg;base64,[A-Za-z0-9+/=]+$')),
  joined date not null
);
create index lp_players_group on public.lp_players (group_id);
create table public.lp_days (
  player_id bigint not null references public.lp_players on delete cascade,
  day date not null,
  reps int not null check (reps between 0 and 5000),
  primary key (player_id, day)
);
alter table public.lp_groups enable row level security;
alter table public.lp_players enable row level security;
alter table public.lp_days enable row level security;
revoke all on public.lp_groups, public.lp_players, public.lp_days from anon, authenticated;

create function public.lp_today() returns date language sql stable set search_path = '' as
$$ select (now() at time zone 'Europe/Berlin')::date $$;
create function public.lp_hash(t text) returns text language sql immutable set search_path = '' as
$$ select encode(sha256(convert_to(t, 'UTF8')), 'hex') $$;
create function public.lp_secret() returns text language sql volatile set search_path = '' as
$$ select replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', '') $$;

-- Verpasste, abgeschlossene Tage. Der Beitrittstag ist frei.
create function public.lp_missed(p bigint) returns table (day date) language sql stable set search_path = '' as $$
  select d::date
  from public.lp_players pl join public.lp_groups g on g.id = pl.group_id
  cross join lateral generate_series((greatest(pl.joined, g.start_day) + 1)::timestamp, least(public.lp_today() - 1, g.end_day)::timestamp, interval '1 day') d
  left join public.lp_days x on x.player_id = pl.id and x.day = d::date
  where pl.id = p and coalesce(x.reps, 0) < g.start_goal + (d::date - g.start_day)
  order by 1
$$;

create function public.lp_add_player(gid bigint, pname text, pavatar text) returns text language plpgsql volatile set search_path = '' as $$
declare tok text := public.lp_secret();
begin
  perform 1 from public.lp_groups where id = gid for update;
  if (select count(*) from public.lp_players where group_id = gid) >= 50 then raise exception 'Gruppe ist voll'; end if;
  insert into public.lp_players (group_id, token_hash, name, avatar, joined)
  values (gid, public.lp_hash(tok), btrim(pname), coalesce(pavatar, ''), public.lp_today());
  return tok;
end $$;

create function public.lp_create_group(gname text, start_goal int, pname text, pavatar text) returns json
language plpgsql volatile security definer set search_path = '' as $$
declare c text := left(public.lp_secret(), 12); gid bigint; t date := public.lp_today();
begin
  insert into public.lp_groups (code, name, start_goal, start_day, end_day)
  values (c, btrim(gname), start_goal, t, make_date(extract(year from t)::int, 12, 31)) returning id into gid;
  return json_build_object('code', c, 'token', public.lp_add_player(gid, pname, pavatar));
end $$;

create function public.lp_group_info(gcode text) returns json language sql stable security definer set search_path = '' as $$
  select json_build_object('name', g.name, 'goal', g.start_goal + greatest(0, public.lp_today() - g.start_day),
    'over', public.lp_today() > g.end_day,
    'players', (select coalesce(json_agg(p.name order by p.id), '[]') from public.lp_players p where p.group_id = g.id))
  from public.lp_groups g where g.code = gcode
$$;

create function public.lp_join(gcode text, pname text, pavatar text) returns json
language plpgsql volatile security definer set search_path = '' as $$
declare g public.lp_groups;
begin
  select * into g from public.lp_groups where code = gcode;
  if g.id is null then raise exception 'Gruppe nicht gefunden'; end if;
  if public.lp_today() > g.end_day then raise exception 'Das Spiel ist schon zu Ende'; end if;
  return json_build_object('token', public.lp_add_player(g.id, pname, pavatar));
end $$;

create function public.lp_state(token text) returns json language sql stable security definer set search_path = '' as $$
  select json_build_object('today', public.lp_today(), 'me', me.id, 'code', g.code, 'name', g.name,
    'start', g.start_goal, 'from', g.start_day, 'end', g.end_day, 'pot', g.pot_url,
    'boss', me.id = (select min(b.id) from public.lp_players b where b.group_id = g.id),
    'players', (select json_agg(json_build_object('id', p.id, 'name', p.name, 'av', left(md5(p.avatar), 8), 'joined', p.joined,
        'missed', (select coalesce(json_agg(m.day), '[]') from public.lp_missed(p.id) m),
        'days', (select coalesce(json_object_agg(x.day, x.reps), '{}') from public.lp_days x where x.player_id = p.id)) order by p.id)
      from public.lp_players p where p.group_id = g.id))
  from public.lp_players me join public.lp_groups g on g.id = me.group_id
  where me.token_hash = public.lp_hash(token)
$$;

create function public.lp_avatars(token text) returns json language sql stable security definer set search_path = '' as $$
  select json_object_agg(p.id, p.avatar) from public.lp_players p
  where p.group_id = (select group_id from public.lp_players where token_hash = public.lp_hash(token))
$$;

-- Nur der heutige Tag ist änderbar, und nur solange man dabei ist.
create function public.lp_save(token text, on_day date, reps int) returns void
language plpgsql volatile security definer set search_path = '' as $$
declare pid bigint; e date;
begin
  select p.id, g.end_day into pid, e from public.lp_players p join public.lp_groups g on g.id = p.group_id where p.token_hash = public.lp_hash(token);
  if pid is null then raise exception 'Profil nicht gefunden'; end if;
  if on_day <> public.lp_today() or on_day > e then raise exception 'Dieser Tag ist abgeschlossen'; end if;
  if (select count(*) from public.lp_missed(pid)) > 3 then raise exception 'Du bist ausgeschieden'; end if;
  insert into public.lp_days values (pid, on_day, lp_save.reps)
  on conflict (player_id, day) do update set reps = excluded.reps;
end $$;

create function public.lp_profile(token text, pname text, pavatar text) returns void
language sql volatile security definer set search_path = '' as $$
  update public.lp_players set name = btrim(pname), avatar = coalesce(pavatar, avatar) where token_hash = public.lp_hash(token)
$$;
-- Link zur Gruppenkasse: nur wer die Gruppe gestartet hat (danach das dienstälteste Mitglied).
create function public.lp_pot(token text, url text) returns void language plpgsql volatile security definer set search_path = '' as $$
declare m public.lp_players;
begin
  select * into m from public.lp_players where token_hash = public.lp_hash(token);
  if m.id is null or m.id <> (select min(id) from public.lp_players where group_id = m.group_id) then raise exception 'Nur wer die Gruppe leitet, kann den Link ändern'; end if;
  update public.lp_groups set pot_url = btrim(url) where id = m.group_id;
end $$;
create function public.lp_leave(token text) returns void language sql volatile security definer set search_path = '' as $$
  delete from public.lp_players where token_hash = public.lp_hash(token)
$$;

do $$ declare f record; begin
  for f in select p.oid::regprocedure s, p.prosecdef d from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname like 'lp\_%' loop
    execute format('revoke all on function %s from public, anon, authenticated', f.s);
    if f.d then execute format('grant execute on function %s to anon', f.s); end if;
  end loop;
end $$;
