-- Push-Benachrichtigungen. Alle Zeiten gelten in Europe/Berlin, Minuten zählen ab Mitternacht.
create table public.lp_config (key text primary key, value text not null);
create table public.lp_push (
  endpoint text primary key check (char_length(endpoint) < 1000 and endpoint ~ '^https://([a-z0-9-]+\.)*(push\.apple\.com|fcm\.googleapis\.com|push\.services\.mozilla\.com|notify\.windows\.com)/'),
  player_id bigint not null references public.lp_players on delete cascade,
  p256dh text not null check (p256dh ~ '^[A-Za-z0-9_-]{80,100}$'),
  auth text not null check (auth ~ '^[A-Za-z0-9_-]{16,40}$')
);
create index lp_push_player on public.lp_push (player_id);
create table public.lp_sent (
  player_id bigint not null references public.lp_players on delete cascade,
  day date not null, kind text not null, primary key (player_id, day, kind)
);
create table public.lp_outbox (
  id bigint generated always as identity primary key,
  player_id bigint not null references public.lp_players on delete cascade,
  title text not null, body text not null, tag text not null,
  created_at timestamptz not null default now()
);
create index lp_outbox_player on public.lp_outbox (player_id);
alter table public.lp_players
  add n_times int[] not null default '{480}' check (cardinality(n_times) <= 24 and 0 <= all (n_times) and 1439 >= all (n_times)),
  add n_every int not null default 0 check (n_every in (0, 1, 2, 3, 4)),
  add n_h4 boolean not null default true,
  add n_h2 boolean not null default true,
  add n_friends boolean not null default true;
alter table public.lp_days add done_at timestamptz;
alter table public.lp_config enable row level security;
alter table public.lp_push enable row level security;
alter table public.lp_sent enable row level security;
alter table public.lp_outbox enable row level security;
revoke all on public.lp_config, public.lp_push, public.lp_sent, public.lp_outbox from anon, authenticated;
insert into public.lp_config values ('hook', public.lp_secret());

create or replace function public.lp_save(token text, on_day date, reps int) returns void
language plpgsql volatile security definer set search_path = '' as $$
declare pid bigint; g public.lp_groups;
begin
  select p.id into pid from public.lp_players p where p.token_hash = public.lp_hash(token);
  if pid is null then raise exception 'Profil nicht gefunden'; end if;
  select gr.* into g from public.lp_groups gr join public.lp_players p on p.group_id = gr.id where p.id = pid;
  if on_day <> public.lp_today() or on_day > g.end_day then raise exception 'Dieser Tag ist abgeschlossen'; end if;
  if (select count(*) from public.lp_missed(pid)) > 3 then raise exception 'Du bist ausgeschieden'; end if;
  insert into public.lp_days as d values (pid, on_day, lp_save.reps, case when lp_save.reps >= g.start_goal + (on_day - g.start_day) then now() end)
  on conflict (player_id, day) do update set reps = excluded.reps, done_at = coalesce(d.done_at, excluded.done_at);
end $$;

-- Stellt fällige Nachrichten in den Ausgang. Jede Art geht pro Person und Tag nur einmal raus.
create function public.lp_tick(at timestamptz default now()) returns int language plpgsql volatile set search_path = '' as $$
declare t timestamp := at at time zone 'Europe/Berlin'; d date := t::date; m int := extract(hour from t)::int * 60 + extract(minute from t)::int; r record; n int := 0; c int;
begin
  for r in
    with base as (
      select p.*, g.start_goal + (d - g.start_day) as goal, coalesce(x.reps, 0) as reps,
        (select count(*) from public.lp_missed(p.id)) > 3 as is_out, coalesce((select min(u) from unnest(p.n_times) u), 480) as first
      from public.lp_players p join public.lp_groups g on g.id = p.group_id
      left join public.lp_days x on x.player_id = p.id and x.day = d
      where d <= g.end_day and exists (select 1 from public.lp_push s where s.player_id = p.id)
    ), open as (
      select *, goal - reps as rest, (m - first) / 60 / greatest(n_every, 1) as k from base where not is_out and reps < goal
    )
    -- eigene Zeiten: die erste nennt das Tagesziel, jede weitere den Rest
    select id, 't' || u as kind,
      case when u = first then format('Heute sind es %s Liegestütze', goal) else format('Noch %s Liegestütze', rest) end as title,
      case when u <> first then 'Deine Erinnerung: Die stehen heute noch aus.' when reps = 0 then 'Je früher du anfängst, desto entspannter wird der Tag.' else format('%s hast du schon, %s fehlen noch.', reps, rest) end as body
    from open, unnest(n_times) u where m between u and u + 14
    union all
    select id, 'h4', format('Noch %s Liegestütze', rest), 'In 4 Stunden ist der Tag vorbei. Jetzt ist ein guter Moment.' from open where n_h4 and m between 1200 and 1214 and not exists (select 1 from unnest(n_times) u where u between 1186 and 1214)
    union all
    select id, 'h2', format('Nur noch 2 Stunden, %s fehlen', rest), 'Gib Gas, sonst kostet dich der Tag einen Joker.' from open where n_h2 and m between 1320 and 1334 and not exists (select 1 from unnest(n_times) u where u between 1306 and 1334)
    union all
    select id, 'p' || k, format('Noch %s Liegestütze übrig', rest), 'Langsam Gas geben, dann schaffst du es heute locker.'
    from open where n_every > 0 and m > first and k >= 1 and m - first - k * n_every * 60 < 15 and m < 1320
      and not (n_h4 and abs(first + k * n_every * 60 - 1200) < 30) and not (n_h2 and first + k * n_every * 60 > 1290)
      and not exists (select 1 from unnest(n_times) u where abs(first + k * n_every * 60 - u) < 15)
    union all
    select b.id, 'f' || o.id, format('%s hat es heute geschafft', o.name),
      case when b.is_out then format('%s Liegestütze sind im Kasten.', y.reps) when b.reps >= b.goal then 'Du auch. Stark!' else format('Bei dir fehlen noch %s.', b.goal - b.reps) end
    from base b join public.lp_players o on o.group_id = b.group_id and o.id <> b.id
    join public.lp_days y on y.player_id = o.id and y.day = d
    where b.n_friends and y.reps >= b.goal and y.done_at > at - interval '15 minutes'
  loop
    insert into public.lp_sent values (r.id, d, r.kind) on conflict do nothing;
    get diagnostics c = row_count;
    if c > 0 then insert into public.lp_outbox (player_id, title, body, tag) values (r.id, r.title, r.body, case when r.kind like 'f%' then r.kind else 'remind' end); n := n + 1; end if;
  end loop;
  return n;
end $$;

-- Ruft den Versand nur auf, wenn etwas im Ausgang liegt.
create function public.lp_kick() returns void language plpgsql volatile set search_path = '' as $$
begin
  delete from public.lp_outbox where created_at < now() - interval '30 minutes';
  if exists (select 1 from public.lp_outbox) then
    perform net.http_post(url := (select value from public.lp_config where key = 'url'), body := '{}'::jsonb,
      headers := jsonb_build_object('Content-Type', 'application/json', 'x-lp-hook', (select value from public.lp_config where key = 'hook')));
  end if;
end $$;
create function public.lp_cron() returns void language plpgsql volatile set search_path = '' as $$
begin
  perform public.lp_tick();
  perform public.lp_kick();
  delete from public.lp_sent where day < public.lp_today() - 2;
end $$;

-- Nur für den Versand (service_role): Nachrichten abholen, Schlüssel einmalig ablegen, tote Geräte löschen.
create function public.lp_claim(hook text) returns json language plpgsql volatile set search_path = '' as $$
declare j json;
begin
  if hook is distinct from (select value from public.lp_config where key = 'hook') then raise exception 'Nicht erlaubt'; end if;
  with o as (delete from public.lp_outbox returning *)
  select json_build_object('pub', (select value from public.lp_config where key = 'vapid_pub'), 'priv', (select value from public.lp_config where key = 'vapid_priv'),
    'items', coalesce((select json_agg(json_build_object('endpoint', s.endpoint, 'p256dh', s.p256dh, 'auth', s.auth, 'title', o.title, 'body', o.body, 'tag', o.tag)) from o join public.lp_push s on s.player_id = o.player_id), '[]'::json)) into j;
  return j;
end $$;
create function public.lp_vapid_init(pub text, priv text) returns void language sql volatile set search_path = '' as $$
  insert into public.lp_config select * from (values ('vapid_pub', pub), ('vapid_priv', priv)) v
  where not exists (select 1 from public.lp_config where key = 'vapid_pub')
$$;
create function public.lp_gone(ep text) returns void language sql volatile set search_path = '' as $$ delete from public.lp_push where endpoint = ep $$;

-- Für die App
create function public.lp_vapid() returns text language sql stable security definer set search_path = '' as $$ select value from public.lp_config where key = 'vapid_pub' $$;
create function public.lp_notify(token text) returns json language sql stable security definer set search_path = '' as $$
  select json_build_object('times', n_times, 'every', n_every, 'h4', n_h4, 'h2', n_h2, 'friends', n_friends) from public.lp_players where token_hash = public.lp_hash(token)
$$;
create function public.lp_notify_set(token text, times int[], every int, h4 boolean, h2 boolean, friends boolean) returns void language sql volatile security definer set search_path = '' as $$
  update public.lp_players set n_times = coalesce((select array_agg(distinct t order by t) from unnest(times) t), '{}'), n_every = every, n_h4 = h4, n_h2 = h2, n_friends = friends where token_hash = public.lp_hash(token)
$$;
create function public.lp_push_on(token text, endpoint text, p256dh text, auth text) returns void language plpgsql volatile security definer set search_path = '' as $$
declare pid bigint := (select id from public.lp_players where token_hash = public.lp_hash(token));
begin
  if pid is null then raise exception 'Profil nicht gefunden'; end if;
  if (select count(*) from public.lp_push s where s.player_id = pid and s.endpoint <> lp_push_on.endpoint) >= 5 then raise exception 'Zu viele Geräte'; end if;
  insert into public.lp_push as s values (lp_push_on.endpoint, pid, lp_push_on.p256dh, lp_push_on.auth)
  on conflict on constraint lp_push_pkey do update set player_id = excluded.player_id, p256dh = excluded.p256dh, auth = excluded.auth;
end $$;
create function public.lp_push_off(token text, endpoint text) returns void language sql volatile security definer set search_path = '' as $$
  delete from public.lp_push s using public.lp_players p where s.endpoint = lp_push_off.endpoint and p.id = s.player_id and p.token_hash = public.lp_hash(token)
$$;
create function public.lp_push_test(token text) returns void language plpgsql volatile security definer set search_path = '' as $$
declare pid bigint := (select id from public.lp_players where token_hash = public.lp_hash(token)); c int;
begin
  if pid is null then raise exception 'Profil nicht gefunden'; end if;
  insert into public.lp_sent values (pid, public.lp_today(), 'test' || to_char(now(), 'HH24MI')) on conflict do nothing;
  get diagnostics c = row_count;
  if c = 0 then raise exception 'Warte kurz, bevor du noch eine Testnachricht schickst.'; end if;
  insert into public.lp_outbox (player_id, title, body, tag) values (pid, 'Push+1 ist bereit', 'So sehen deine Benachrichtigungen aus.', 'test');
  perform public.lp_kick();
end $$;

do $$ declare f record; begin
  for f in select p.oid::regprocedure s, p.prosecdef d from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname like 'lp\_%' loop
    execute format('revoke all on function %s from public, anon, authenticated', f.s);
    if f.d then execute format('grant execute on function %s to anon', f.s); end if;
  end loop;
end $$;

-- Schlüssel einmalig erzeugen lassen, danach jede Minute prüfen
create extension if not exists pg_net with schema extensions;
create extension if not exists pg_cron;
insert into public.lp_config values ('url', 'https://kbexuxibsgoukfuynvaf.supabase.co/functions/v1/push');
grant execute on function public.lp_claim(text), public.lp_vapid_init(text, text), public.lp_gone(text) to service_role;
select net.http_post(url := (select value from public.lp_config where key = 'url'), body := '{}'::jsonb,
  headers := jsonb_build_object('Content-Type', 'application/json', 'x-lp-hook', (select value from public.lp_config where key = 'hook')));
select cron.schedule('lp-push', '* * * * *', 'select public.lp_cron()');
