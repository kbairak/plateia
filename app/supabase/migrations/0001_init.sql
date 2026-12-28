-- 0001_init.sql — Plateia: complete schema.
--
-- Consolidated from the original 0001–0009 migrations into a single file that
-- represents the final state of the database: types, tables, indexes, triggers,
-- row level security, the public RPC surface, realtime publication, and TTL
-- expiry. Safe to run on a fresh database; `supabase db reset` applies it whole.

create schema if not exists extensions;
create extension if not exists postgis with schema extensions;

do $$ begin
  create type public.post_status as enum ('open', 'closed', 'expired');
exception when duplicate_object then null; end $$;

do $$ begin
  create type public.swipe_direction as enum ('interested', 'skipped');
exception when duplicate_object then null; end $$;

-- profiles -------------------------------------------------------------------
create table if not exists public.profiles (
  id uuid primary key references auth.users (id) on delete cascade,
  handle text not null check (char_length(btrim(handle)) between 1 and 40),
  location extensions.geography(Point, 4326),
  area_label text,
  languages text[] not null default '{}'::text[]
    check (coalesce(array_length(languages, 1), 0) >= 1),
  verified boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

-- posts ----------------------------------------------------------------------
create table if not exists public.posts (
  id uuid primary key default gen_random_uuid(),
  author_id uuid not null references auth.users (id) on delete cascade,
  text text not null check (char_length(btrim(text)) between 1 and 500),
  lang text not null check (lang ~ '^[a-z]{2,3}$'),
  nsfw boolean not null default false,
  is_remote boolean not null default false,
  area_label text,
  location extensions.geography(Point, 4326),
  status public.post_status not null default 'open',
  expires_at timestamptz not null,
  hidden_at timestamptz,
  report_count integer not null default 0,
  interested_count integer not null default 0,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint posts_ttl_window
    check (expires_at > created_at and expires_at <= created_at + interval '30 days'),
  constraint posts_remote_no_location
    check (not is_remote or (location is null and area_label is null))
);

create index if not exists posts_location_gix on public.posts using gist (location);
create index if not exists posts_status_expires_idx on public.posts (status, expires_at);
create index if not exists posts_deck_idx on public.posts (is_remote, nsfw, lang);
create index if not exists posts_author_idx on public.posts (author_id, created_at desc);

-- swipes ---------------------------------------------------------------------
create table if not exists public.swipes (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users (id) on delete cascade,
  post_id uuid not null references public.posts (id) on delete cascade,
  direction public.swipe_direction not null,
  created_at timestamptz not null default now(),
  unique (user_id, post_id)
);
create index if not exists swipes_post_idx on public.swipes (post_id);

-- threads --------------------------------------------------------------------
create table if not exists public.threads (
  id uuid primary key default gen_random_uuid(),
  post_id uuid references public.posts (id) on delete set null,
  participant_a uuid not null references auth.users (id) on delete cascade,
  participant_b uuid not null references auth.users (id) on delete cascade,
  created_at timestamptz not null default now(),
  constraint threads_canonical check (participant_a < participant_b),
  unique (post_id, participant_a, participant_b)
);

-- messages -------------------------------------------------------------------
create table if not exists public.messages (
  id uuid primary key default gen_random_uuid(),
  thread_id uuid not null references public.threads (id) on delete cascade,
  sender_id uuid not null references auth.users (id) on delete cascade,
  body text not null check (char_length(btrim(body)) between 1 and 4000),
  created_at timestamptz not null default now()
);
create index if not exists messages_thread_idx on public.messages (thread_id, created_at);

-- reports --------------------------------------------------------------------
create table if not exists public.reports (
  id uuid primary key default gen_random_uuid(),
  reporter_id uuid not null references auth.users (id) on delete cascade,
  post_id uuid not null references public.posts (id) on delete cascade,
  reason text not null check (char_length(btrim(reason)) between 1 and 200),
  created_at timestamptz not null default now(),
  unique (reporter_id, post_id)
);
create index if not exists reports_post_idx on public.reports (post_id);

-- blocks ---------------------------------------------------------------------
create table if not exists public.blocks (
  id uuid primary key default gen_random_uuid(),
  blocker_id uuid not null references auth.users (id) on delete cascade,
  blocked_id uuid not null references auth.users (id) on delete cascade,
  created_at timestamptz not null default now(),
  unique (blocker_id, blocked_id),
  constraint blocks_no_self check (blocker_id <> blocked_id)
);

-- thread_reads ---------------------------------------------------------------
-- Per-thread read marks, so the chat list can flag unread chats and the nav can
-- badge how many have unread messages. "Unread" is derived, not stored as a
-- flag: a thread is unread for me when it has a message from the *other*
-- participant newer than the last time I opened it. Reached only through the
-- SECURITY DEFINER RPCs below, so RLS has no policies (nothing reads it direct).
create table if not exists public.thread_reads (
  thread_id uuid not null references public.threads (id) on delete cascade,
  user_id uuid not null references auth.users (id) on delete cascade,
  last_read_at timestamptz not null default now(),
  primary key (thread_id, user_id)
);

-- triggers -------------------------------------------------------------------
-- derived counters and timestamps
create or replace function public.tg_set_updated_at()
returns trigger
language plpgsql
as $$
begin
  new.updated_at = now();
  return new;
end $$;

drop trigger if exists posts_set_updated_at on public.posts;
create trigger posts_set_updated_at
  before update on public.posts
  for each row execute function public.tg_set_updated_at();

-- interested_count tracks transitions into/out of 'interested' only
create or replace function public.tg_swipe_count()
returns trigger
language plpgsql
as $$
begin
  if tg_op = 'INSERT' then
    if new.direction = 'interested' then
      update public.posts set interested_count = interested_count + 1 where id = new.post_id;
    end if;
    return new;
  elsif tg_op = 'UPDATE' then
    if old.direction = 'interested' and new.direction <> 'interested' then
      update public.posts set interested_count = greatest(interested_count - 1, 0) where id = new.post_id;
    elsif old.direction <> 'interested' and new.direction = 'interested' then
      update public.posts set interested_count = interested_count + 1 where id = new.post_id;
    end if;
    return new;
  else
    if old.direction = 'interested' then
      update public.posts set interested_count = greatest(interested_count - 1, 0) where id = old.post_id;
    end if;
    return old;
  end if;
end $$;

drop trigger if exists swipes_count on public.swipes;
create trigger swipes_count
  after insert or update or delete on public.swipes
  for each row execute function public.tg_swipe_count();

-- report_count + auto-hide after 3 distinct reports (never un-hides)
create or replace function public.tg_report_count()
returns trigger
language plpgsql
as $$
begin
  update public.posts
     set report_count = report_count + 1,
         hidden_at = case
           when report_count + 1 >= 3 then coalesce(hidden_at, now())
           else hidden_at
         end
   where id = new.post_id;
  return new;
end $$;

drop trigger if exists reports_count on public.reports;
create trigger reports_count
  after insert on public.reports
  for each row execute function public.tg_report_count();

-- row level security ---------------------------------------------------------
-- Public reads go through SECURITY DEFINER functions; direct table reads are
-- owner/member scoped only.
alter table public.profiles     enable row level security;
alter table public.posts        enable row level security;
alter table public.swipes       enable row level security;
alter table public.threads      enable row level security;
alter table public.messages     enable row level security;
alter table public.reports      enable row level security;
alter table public.blocks       enable row level security;
alter table public.thread_reads enable row level security;

-- profiles: only your own row is directly readable
drop policy if exists profiles_select_own on public.profiles;
create policy profiles_select_own on public.profiles
  for select using (auth.uid() = id);

-- posts: only your own rows are directly readable
drop policy if exists posts_select_own on public.posts;
create policy posts_select_own on public.posts
  for select using (auth.uid() = author_id);

-- swipes: your own
drop policy if exists swipes_select_own on public.swipes;
create policy swipes_select_own on public.swipes
  for select using (auth.uid() = user_id);

-- threads: participants only
drop policy if exists threads_select_member on public.threads;
create policy threads_select_member on public.threads
  for select using (auth.uid() = participant_a or auth.uid() = participant_b);

-- messages: participants read
drop policy if exists messages_select_member on public.messages;
create policy messages_select_member on public.messages
  for select using (
    exists (
      select 1 from public.threads t
      where t.id = messages.thread_id
        and (auth.uid() = t.participant_a or auth.uid() = t.participant_b)
    )
  );

-- messages: participants write, as themselves, and never while blocked either way
drop policy if exists messages_insert_member on public.messages;
create policy messages_insert_member on public.messages
  for insert with check (
    sender_id = auth.uid()
    and exists (
      select 1 from public.threads t
      where t.id = messages.thread_id
        and (auth.uid() = t.participant_a or auth.uid() = t.participant_b)
        and not exists (
          select 1 from public.blocks b
          where (b.blocker_id = t.participant_a and b.blocked_id = t.participant_b)
             or (b.blocker_id = t.participant_b and b.blocked_id = t.participant_a)
        )
    )
  );

-- reports: your own
drop policy if exists reports_select_own on public.reports;
create policy reports_select_own on public.reports
  for select using (auth.uid() = reporter_id);

-- blocks: your own
drop policy if exists blocks_select_own on public.blocks;
create policy blocks_select_own on public.blocks
  for select using (auth.uid() = blocker_id);

-- functions ------------------------------------------------------------------
-- Public read/mutate RPCs (SECURITY DEFINER). All run with a pinned search_path
-- and reject anonymous callers. Privileges are applied at the end of the file.

-- profile -------------------------------------------------------------------
create or replace function public.upsert_my_profile(
  p_handle text,
  p_languages text[],
  p_longitude double precision,
  p_latitude double precision,
  p_area_label text
) returns void
language plpgsql security definer set search_path = public, extensions, pg_temp as $$
declare
  v_uid uuid := auth.uid();
  v_loc extensions.geography;
begin
  if v_uid is null then raise exception 'not_authenticated' using errcode = '28000'; end if;
  if p_handle is null or char_length(btrim(p_handle)) = 0 then
    raise exception 'handle_required' using errcode = '22023';
  end if;
  if p_languages is null or array_length(p_languages, 1) is null then
    raise exception 'languages_required' using errcode = '22023';
  end if;

  if p_longitude is not null and p_latitude is not null then
    v_loc := extensions.st_point(p_longitude, p_latitude)::extensions.geography;
  end if;

  insert into public.profiles (id, handle, languages, location, area_label)
  values (v_uid, btrim(p_handle), p_languages, v_loc, p_area_label)
  on conflict (id) do update
    set handle = excluded.handle,
        languages = excluded.languages,
        location = coalesce(excluded.location, public.profiles.location),
        area_label = coalesce(excluded.area_label, public.profiles.area_label),
        updated_at = now();
end $$;

-- create post ---------------------------------------------------------------
create or replace function public.create_post(
  p_text text,
  p_ttl_seconds integer,
  p_nsfw boolean,
  p_lang text,
  p_is_remote boolean,
  p_longitude double precision,
  p_latitude double precision,
  p_area_label text
) returns uuid
language plpgsql security definer set search_path = public, extensions, pg_temp as $$
declare
  v_uid uuid := auth.uid();
  v_allowed integer[] := array[3600, 86400, 259200, 604800, 1209600, 2592000];
  v_recent integer;
  v_remote boolean := coalesce(p_is_remote, false);
  v_loc extensions.geography;
  v_id uuid;
begin
  if v_uid is null then raise exception 'not_authenticated' using errcode = '28000'; end if;
  if p_text is null or char_length(btrim(p_text)) = 0 or char_length(p_text) > 500 then
    raise exception 'invalid_text' using errcode = '22023';
  end if;
  if p_ttl_seconds is null or not (p_ttl_seconds = any (v_allowed)) then
    raise exception 'invalid_ttl' using errcode = '22023';
  end if;
  if p_lang is null or p_lang !~ '^[a-z]{2,3}$' then
    raise exception 'invalid_lang' using errcode = '22023';
  end if;
  if v_remote and ((p_longitude is not null or p_latitude is not null) or p_area_label is not null) then
    raise exception 'remote_has_location' using errcode = '22023';
  end if;

  select count(*) into v_recent
    from public.posts
   where author_id = v_uid and created_at > now() - interval '24 hours';
  if v_recent >= 10 then raise exception 'rate_limited' using errcode = '42901'; end if;

  if not v_remote and p_longitude is not null and p_latitude is not null then
    v_loc := extensions.st_point(p_longitude, p_latitude)::extensions.geography;
  end if;

  insert into public.posts (author_id, text, lang, nsfw, is_remote, location, area_label, expires_at)
  values (
    v_uid, btrim(p_text), p_lang, coalesce(p_nsfw, false), v_remote,
    v_loc,
    case when v_remote then null else p_area_label end,
    now() + make_interval(secs => p_ttl_seconds)
  )
  returning id into v_id;

  return v_id;
end $$;

-- deck ----------------------------------------------------------------------
-- Keyset pagination. Each call takes an optional p_limit and an opaque p_cursor
-- (the previous page's last row_cursor) and returns a row_cursor per row.
-- Ordering is deterministic with id as the final tiebreak, and the cursor
-- encodes the exact sort key, so pages never skip or duplicate rows even when
-- the set shrinks (the viewer swipes) or grows (new posts) between requests.
--
-- Sort keys are expressed as a fully ascending tuple so a single row comparison
-- can page it:
--   recent/none : (-epoch(created_at), id)
--   nearest     : (coalesce(distance, 1e12), -epoch(created_at), id)
-- The 1e12 sentinel keeps null-distance posts (area-only / remote) last.
create or replace function public.get_deck(
  p_reach text,
  p_sort text,
  p_radius_km integer,
  p_include_nsfw boolean,
  p_languages text[] default null,
  p_limit integer default null,
  p_cursor text default null
)
returns table (
  post_id uuid,
  post_text text,
  lang text,
  nsfw boolean,
  is_remote boolean,
  area_label text,
  distance_m integer,
  created_at timestamptz,
  expires_at timestamptz,
  interested_count integer,
  row_cursor text
)
language plpgsql security definer set search_path = public, extensions, pg_temp as $$
declare
  v_uid uuid := auth.uid();
  v_loc extensions.geography;
  v_area text;
  v_radius integer := greatest(1, least(coalesce(p_radius_km, 25), 100));
  v_reach text := coalesce(p_reach, 'near');
  v_sort text := coalesce(p_sort, 'recent');
  v_limit integer := greatest(1, least(coalesce(p_limit, 30), 100));
  v_cur_k1 numeric;
  v_cur_k2 numeric;
  v_cur_id uuid;
  v_parts text[];
begin
  if v_uid is null then raise exception 'not_authenticated' using errcode = '28000'; end if;
  select pr.location, pr.area_label into v_loc, v_area from public.profiles pr where pr.id = v_uid;

  if p_cursor is not null and p_cursor <> '' then
    v_parts := string_to_array(p_cursor, '|');
    if v_sort = 'nearest' then
      v_cur_k1 := v_parts[1]::numeric;
      v_cur_k2 := v_parts[2]::numeric;
      v_cur_id := v_parts[3]::uuid;
    else
      v_cur_k1 := v_parts[1]::numeric;
      v_cur_id := v_parts[2]::uuid;
    end if;
  end if;

  return query
    with base as (
      select
        p.id,
        p.text,
        p.lang,
        p.nsfw,
        p.is_remote,
        p.area_label,
        case
          when p.is_remote or p.location is null or v_loc is null then null
          else round(extensions.st_distance(p.location, v_loc) / 1000.0)::int
        end as distance_m,
        p.created_at,
        p.expires_at,
        p.interested_count,
        -extract(epoch from p.created_at) as neg_epoch,
        coalesce(
          case
            when p.is_remote or p.location is null or v_loc is null then null
            else extensions.st_distance(p.location, v_loc)
          end,
          1e12::double precision
        )::numeric as sort_dist
      from public.posts p
      -- Author-exists guard only: no author columns are returned to the client.
      join public.profiles au on au.id = p.author_id
      where p.status = 'open'
        and p.expires_at > now()
        and p.hidden_at is null
        and p.author_id <> v_uid
        and not exists (select 1 from public.swipes s where s.post_id = p.id and s.user_id = v_uid)
        and not exists (
          select 1 from public.blocks b
          where (b.blocker_id = v_uid and b.blocked_id = p.author_id)
             or (b.blocker_id = p.author_id and b.blocked_id = v_uid)
        )
        and (p_include_nsfw or p.nsfw = false)
        and (p_languages is null or array_length(p_languages, 1) is null or p.lang = any (p_languages))
        and (
          case v_reach
            when 'near' then
              (not p.is_remote) and (
                (p.location is not null and v_loc is not null
                  and extensions.st_dwithin(p.location, v_loc, v_radius * 1000))
                or (p.location is null and p.area_label is not null and v_area is not null
                  and lower(p.area_label) = lower(v_area))
              )
            when 'remote' then p.is_remote
            else
              p.is_remote or (
                (not p.is_remote) and (
                  (p.location is not null and v_loc is not null
                    and extensions.st_dwithin(p.location, v_loc, v_radius * 1000))
                  or (p.location is null and p.area_label is not null and v_area is not null
                    and lower(p.area_label) = lower(v_area))
                )
              )
          end
        )
    )
    select
      b.id,
      b.text,
      b.lang,
      b.nsfw,
      b.is_remote,
      b.area_label,
      b.distance_m,
      b.created_at,
      b.expires_at,
      b.interested_count,
      case when v_sort = 'nearest'
        then format('%s|%s|%s', b.sort_dist, b.neg_epoch, b.id)
        else format('%s|%s', b.neg_epoch, b.id)
      end as row_cursor
    from base b
    where
      p_cursor is null
      or p_cursor = ''
      or (v_sort = 'nearest' and (b.sort_dist, b.neg_epoch, b.id) > (v_cur_k1, v_cur_k2, v_cur_id))
      or (v_sort <> 'nearest' and (b.neg_epoch, b.id) > (v_cur_k1, v_cur_id))
    order by
      case when v_sort = 'nearest' then b.sort_dist else null end asc,
      b.neg_epoch asc,
      b.id asc
    limit v_limit;
end $$;

-- swipe ---------------------------------------------------------------------
create or replace function public.swipe_post(
  p_post_id uuid,
  p_direction public.swipe_direction
) returns void
language plpgsql security definer set search_path = public, extensions, pg_temp as $$
declare
  v_uid uuid := auth.uid();
  v_post public.posts;
begin
  if v_uid is null then raise exception 'not_authenticated' using errcode = '28000'; end if;
  select * into v_post from public.posts where id = p_post_id;
  if not found then raise exception 'post_unavailable' using errcode = 'P0001'; end if;
  if v_post.author_id = v_uid then raise exception 'own_post' using errcode = 'P0001'; end if;
  if v_post.status <> 'open' or v_post.expires_at <= now() or v_post.hidden_at is not null then
    raise exception 'post_unavailable' using errcode = 'P0001';
  end if;

  insert into public.swipes (user_id, post_id, direction)
  values (v_uid, p_post_id, p_direction)
  on conflict (user_id, post_id) do nothing;
end $$;

-- undo swipe ------------------------------------------------------------------
-- Let a user take back their own swipe so the post returns to the deck. Only the
-- caller's row is touched; the interested_count trigger handles the (un)interest
-- transition if an interested row is removed.
create or replace function public.undo_swipe(p_post_id uuid)
returns void
language plpgsql security definer set search_path = public, extensions, pg_temp as $$
declare
  v_uid uuid := auth.uid();
begin
  if v_uid is null then raise exception 'not_authenticated' using errcode = '28000'; end if;
  delete from public.swipes where user_id = v_uid and post_id = p_post_id;
end $$;

-- interested shortlist -------------------------------------------------------
create or replace function public.get_interested(
  p_limit integer default null,
  p_cursor text default null
)
returns table (
  post_id uuid,
  post_text text,
  lang text,
  nsfw boolean,
  is_remote boolean,
  area_label text,
  distance_m integer,
  created_at timestamptz,
  expires_at timestamptz,
  interested_count integer,
  thread_id uuid,
  row_cursor text
)
language plpgsql security definer set search_path = public, extensions, pg_temp as $$
declare
  v_uid uuid := auth.uid();
  v_loc extensions.geography;
  v_limit integer := greatest(1, least(coalesce(p_limit, 30), 100));
  v_cur_k1 numeric;
  v_cur_id uuid;
  v_parts text[];
begin
  if v_uid is null then raise exception 'not_authenticated' using errcode = '28000'; end if;
  select pr.location into v_loc from public.profiles pr where pr.id = v_uid;

  if p_cursor is not null and p_cursor <> '' then
    v_parts := string_to_array(p_cursor, '|');
    v_cur_k1 := v_parts[1]::numeric;
    v_cur_id := v_parts[2]::uuid;
  end if;

  return query
    with base as (
      select
        p.id,
        p.text,
        p.lang,
        p.nsfw,
        p.is_remote,
        p.area_label,
        case
          when p.is_remote or p.location is null or v_loc is null then null
          else round(extensions.st_distance(p.location, v_loc) / 1000.0)::int
        end as distance_m,
        p.created_at,
        p.expires_at,
        p.interested_count,
        (
          -- Any thread between me and this post's author: the shortlist button
          -- reads "Go to chat" instead of "Start chat" when one already exists.
          select t.id from public.threads t
           where t.post_id = p.id
             and (t.participant_a = v_uid or t.participant_b = v_uid)
           limit 1
        ) as thread_id,
        -extract(epoch from p.created_at) as neg_epoch
      from public.swipes s
      join public.posts p on p.id = s.post_id
      -- Author-exists guard only: no author columns are returned to the client.
      join public.profiles au on au.id = p.author_id
      where s.user_id = v_uid
        and s.direction = 'interested'
        and p.status = 'open'
        and p.expires_at > now()
        and p.hidden_at is null
    )
    select
      b.id,
      b.text,
      b.lang,
      b.nsfw,
      b.is_remote,
      b.area_label,
      b.distance_m,
      b.created_at,
      b.expires_at,
      b.interested_count,
      b.thread_id,
      format('%s|%s', b.neg_epoch, b.id)
    from base b
    where p_cursor is null or p_cursor = '' or (b.neg_epoch, b.id) > (v_cur_k1, v_cur_id)
    order by b.neg_epoch asc, b.id asc
    limit v_limit;
end $$;

-- exact shortlist size for the nav badge (cheap, unpaginated) ------------------
create or replace function public.count_my_interested()
returns integer
language sql security definer set search_path = public, extensions, pg_temp as $$
  select count(*)::int
    from public.swipes s
    join public.posts p on p.id = s.post_id
   where s.user_id = auth.uid()
     and s.direction = 'interested'
     and p.status = 'open'
     and p.expires_at > now()
     and p.hidden_at is null;
$$;

create or replace function public.discard_interested(p_post_id uuid)
returns void
language plpgsql security definer set search_path = public, extensions, pg_temp as $$
begin
  if auth.uid() is null then raise exception 'not_authenticated' using errcode = '28000'; end if;
  update public.swipes
     set direction = 'skipped'
   where user_id = auth.uid() and post_id = p_post_id and direction = 'interested';
end $$;

-- chat ----------------------------------------------------------------------
create or replace function public.start_chat(p_post_id uuid)
returns uuid
language plpgsql security definer set search_path = public, extensions, pg_temp as $$
declare
  v_uid uuid := auth.uid();
  v_post public.posts;
  v_a uuid;
  v_b uuid;
  v_has boolean;
  v_id uuid;
begin
  if v_uid is null then raise exception 'not_authenticated' using errcode = '28000'; end if;
  select * into v_post from public.posts where id = p_post_id;
  if not found then raise exception 'post_unavailable' using errcode = 'P0001'; end if;
  if v_post.status <> 'open' or v_post.expires_at <= now() or v_post.hidden_at is not null then
    raise exception 'post_unavailable' using errcode = 'P0001';
  end if;
  if v_post.author_id = v_uid then raise exception 'own_post' using errcode = 'P0001'; end if;

  select exists (
    select 1 from public.swipes s
    where s.user_id = v_uid and s.post_id = p_post_id and s.direction = 'interested'
  ) into v_has;
  if not v_has then raise exception 'not_interested' using errcode = 'P0001'; end if;

  v_a := least(v_uid, v_post.author_id);
  v_b := greatest(v_uid, v_post.author_id);

  insert into public.threads (post_id, participant_a, participant_b)
  values (p_post_id, v_a, v_b)
  on conflict (post_id, participant_a, participant_b)
    do update set post_id = excluded.post_id
  returning id into v_id;

  return v_id;
end $$;

-- Chat list. `my_role` is 'author' when the thread's post belongs to the caller
-- and 'responder' when the caller started the chat from someone else's post.
-- Posts are `on delete set null`; a thread whose post is gone reads 'responder'.
-- A thread is invisible until someone actually messages: tapping "Start chat"
-- opens a thread row, but it must not signal the other person; the first message
-- is what starts the conversation, both ways. `unread` is true when the other
-- participant has a message newer than the caller's last read mark.
create or replace function public.get_my_threads(
  p_limit integer default null,
  p_cursor text default null,
  p_role text default null
)
returns table (
  thread_id uuid,
  post_id uuid,
  post_excerpt text,
  other_handle text,
  last_body text,
  last_at timestamptz,
  blocked boolean,
  unread boolean,
  my_role text,
  row_cursor text
)
language plpgsql security definer set search_path = public, extensions, pg_temp as $$
declare
  v_uid uuid := auth.uid();
  v_limit integer := greatest(1, least(coalesce(p_limit, 30), 100));
  v_cur_k1 numeric;
  v_cur_id uuid;
  v_parts text[];
begin
  if v_uid is null then raise exception 'not_authenticated' using errcode = '28000'; end if;
  if p_cursor is not null and p_cursor <> '' then
    v_parts := string_to_array(p_cursor, '|');
    v_cur_k1 := v_parts[1]::numeric;
    v_cur_id := v_parts[2]::uuid;
  end if;

  return query
    with mine as (
      select
        t.id,
        t.post_id,
        case when t.participant_a = v_uid then t.participant_b else t.participant_a end as other_id,
        t.created_at,
        (select max(m.created_at) from public.messages m where m.thread_id = t.id) as last_msg_at
      from public.threads t
      where (v_uid = t.participant_a or v_uid = t.participant_b)
        and exists (select 1 from public.messages m where m.thread_id = t.id)
    ),
    rows as (
      select
        mine.id,
        mine.post_id,
        (select left(p.text, 80) from public.posts p where p.id = mine.post_id) as post_excerpt,
        case
          when exists (
            select 1 from public.messages m
             where m.thread_id = mine.id and m.sender_id = mine.other_id
          )
          then (select pr.handle from public.profiles pr where pr.id = mine.other_id)
          else null
        end as other_handle,
        (select m.body from public.messages m where m.thread_id = mine.id order by m.created_at desc limit 1) as last_body,
        coalesce(mine.last_msg_at, mine.created_at) as last_at,
        exists (
          select 1 from public.blocks b
          where (b.blocker_id = v_uid and b.blocked_id = mine.other_id)
             or (b.blocker_id = mine.other_id and b.blocked_id = v_uid)
        ) as blocked,
        exists (
          select 1 from public.messages m
           where m.thread_id = mine.id
             and m.sender_id <> v_uid
             and m.created_at > coalesce((
               select r.last_read_at from public.thread_reads r
               where r.thread_id = mine.id and r.user_id = v_uid
             ), 'epoch'::timestamptz)
        ) as unread,
        case
          when exists (select 1 from public.posts p where p.id = mine.post_id and p.author_id = v_uid)
            then 'author'
          else 'responder'
        end as my_role,
        -extract(epoch from coalesce(mine.last_msg_at, mine.created_at)) as neg_epoch
      from mine
    )
    select
      r.id,
      r.post_id,
      r.post_excerpt,
      r.other_handle,
      r.last_body,
      r.last_at,
      r.blocked,
      r.unread,
      r.my_role,
      format('%s|%s', r.neg_epoch, r.id)
    from rows r
    where (p_role is null or r.my_role = p_role)
      and (p_cursor is null or p_cursor = '' or (r.neg_epoch, r.id) > (v_cur_k1, v_cur_id))
    order by r.neg_epoch asc, r.id asc
    limit v_limit;
end $$;

create or replace function public.get_thread(p_thread_id uuid)
returns table (
  thread_id uuid,
  post_id uuid,
  post_excerpt text,
  other_handle text,
  blocked boolean
)
language plpgsql security definer set search_path = public, extensions, pg_temp as $$
declare
  v_uid uuid := auth.uid();
  t public.threads;
  v_other uuid;
begin
  if v_uid is null then raise exception 'not_authenticated' using errcode = '28000'; end if;
  select * into t from public.threads where id = p_thread_id;
  if not found then raise exception 'thread_not_found' using errcode = 'P0002'; end if;
  if v_uid <> t.participant_a and v_uid <> t.participant_b then
    raise exception 'forbidden' using errcode = '42501';
  end if;
  v_other := case when t.participant_a = v_uid then t.participant_b else t.participant_a end;

  return query
    select
      t.id,
      t.post_id,
      (select left(p.text, 80) from public.posts p where p.id = t.post_id),
      case
        when exists (
          select 1 from public.messages m where m.thread_id = t.id and m.sender_id = v_other
        )
        then (select pr.handle from public.profiles pr where pr.id = v_other)
        else null
      end,
      exists (
        select 1 from public.blocks b
        where (b.blocker_id = v_uid and b.blocked_id = v_other)
           or (b.blocker_id = v_other and b.blocked_id = v_uid)
      );
end $$;

-- mark read -------------------------------------------------------------------
create or replace function public.mark_thread_read(p_thread_id uuid)
returns void
language plpgsql security definer set search_path = public, extensions, pg_temp as $$
declare
  v_uid uuid := auth.uid();
begin
  if v_uid is null then raise exception 'not_authenticated' using errcode = '28000'; end if;
  if not exists (
    select 1 from public.threads t
     where t.id = p_thread_id and (v_uid = t.participant_a or v_uid = t.participant_b)
  ) then
    raise exception 'forbidden' using errcode = '42501';
  end if;

  insert into public.thread_reads (thread_id, user_id, last_read_at)
  values (p_thread_id, v_uid, now())
  on conflict (thread_id, user_id) do update set last_read_at = now();
end $$;

-- how many of my threads have unread messages (nav badge) ----------------------
create or replace function public.count_unread_threads()
returns integer
language sql security definer set search_path = public, extensions, pg_temp as $$
  select count(*)::int
    from public.threads t
   where (t.participant_a = auth.uid() or t.participant_b = auth.uid())
     and exists (
       select 1 from public.messages m
        where m.thread_id = t.id
          and m.sender_id <> auth.uid()
          and m.created_at > coalesce((
            select r.last_read_at from public.thread_reads r
            where r.thread_id = t.id and r.user_id = auth.uid()
          ), 'epoch'::timestamptz)
     );
$$;

-- author actions -------------------------------------------------------------
create or replace function public.close_post(p_post_id uuid)
returns void
language plpgsql security definer set search_path = public, extensions, pg_temp as $$
begin
  if auth.uid() is null then raise exception 'not_authenticated' using errcode = '28000'; end if;
  update public.posts
     set status = 'closed', updated_at = now()
   where id = p_post_id and author_id = auth.uid() and status = 'open';
  if not found then raise exception 'not_closable' using errcode = 'P0001'; end if;
end $$;

-- safety ---------------------------------------------------------------------
create or replace function public.report_post(p_post_id uuid, p_reason text)
returns void
language plpgsql security definer set search_path = public, extensions, pg_temp as $$
declare
  v_uid uuid := auth.uid();
  v_recent integer;
begin
  if v_uid is null then raise exception 'not_authenticated' using errcode = '28000'; end if;
  if p_reason is null or char_length(btrim(p_reason)) = 0 then
    raise exception 'reason_required' using errcode = '22023';
  end if;
  select count(*) into v_recent
    from public.reports
   where reporter_id = v_uid and created_at > now() - interval '24 hours';
  if v_recent >= 20 then raise exception 'rate_limited' using errcode = '42901'; end if;

  insert into public.reports (reporter_id, post_id, reason)
  values (v_uid, p_post_id, btrim(p_reason))
  on conflict (reporter_id, post_id) do nothing;
end $$;

create or replace function public.block_user(p_blocked_id uuid)
returns void
language plpgsql security definer set search_path = public, extensions, pg_temp as $$
begin
  if auth.uid() is null then raise exception 'not_authenticated' using errcode = '28000'; end if;
  if p_blocked_id = auth.uid() then raise exception 'cannot_block_self' using errcode = '22023'; end if;
  insert into public.blocks (blocker_id, blocked_id)
  values (auth.uid(), p_blocked_id)
  on conflict (blocker_id, blocked_id) do nothing;
end $$;

-- block by post (avoids exposing author IDs to the client) --------------------
create or replace function public.block_author(p_post_id uuid)
returns void
language plpgsql security definer set search_path = public, extensions, pg_temp as $$
declare
  v_author uuid;
begin
  if auth.uid() is null then raise exception 'not_authenticated' using errcode = '28000'; end if;
  select author_id into v_author from public.posts where id = p_post_id;
  if v_author is null then raise exception 'post_not_found' using errcode = 'P0002'; end if;
  if v_author = auth.uid() then raise exception 'cannot_block_self' using errcode = '22023'; end if;
  insert into public.blocks (blocker_id, blocked_id)
  values (auth.uid(), v_author)
  on conflict (blocker_id, blocked_id) do nothing;
end $$;

-- expiry ---------------------------------------------------------------------
create or replace function public.expire_posts()
returns integer
language sql security definer set search_path = public, extensions, pg_temp as $$
  with upd as (
    update public.posts
       set status = 'expired', updated_at = now()
     where status = 'open' and expires_at <= now()
    returning 1
  )
  select coalesce(count(*), 0)::int from upd;
$$;

-- own profile (safe columns + a location presence flag) ---------------------
create or replace function public.get_my_profile()
returns table (
  id uuid,
  handle text,
  area_label text,
  languages text[],
  verified boolean,
  has_location boolean
)
language sql security definer set search_path = public, extensions, pg_temp as $$
  select p.id, p.handle, p.area_label, p.languages, p.verified, (p.location is not null)
  from public.profiles p
  where p.id = auth.uid();
$$;

-- function privileges: authenticated only ------------------------------------
revoke execute on all functions in schema public from public;
revoke execute on all functions in schema public from anon;
grant execute on all functions in schema public to authenticated;

-- realtime publication + TTL expiry scheduling --------------------------------
do $$ begin
  alter publication supabase_realtime add table public.messages;
exception when duplicate_object then null;
         when undefined_object then null; end $$;

do $$ begin
  alter publication supabase_realtime add table public.threads;
exception when duplicate_object then null;
         when undefined_object then null; end $$;

-- Expiry is a cleanup job only; read RPCs also filter on expires_at > now().
do $$ begin
  create extension if not exists pg_cron;
exception when others then raise notice 'pg_cron unavailable: %', sqlerrm; end $$;

do $$ begin
  perform cron.schedule('plateia_expire_posts', '* * * * *', 'select public.expire_posts();');
exception when others then raise notice 'cron scheduling skipped: %', sqlerrm; end $$;
