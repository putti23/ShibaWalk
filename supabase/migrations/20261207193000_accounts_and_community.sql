begin;

alter table walk_sharing.profiles
  drop constraint profiles_consent_version_check,
  add constraint profiles_consent_version_check check (consent_version in (0, 1, 2)),
  alter column consent_at drop not null,
  add column account_terms_at timestamptz,
  add column activities_erased_at timestamptz,
  add column last_app_login_at timestamptz;

create function public.sharing_open_account(p_accept boolean, p_name text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare profile walk_sharing.profiles%rowtype;
begin
  if auth.uid() is null or p_accept is null then raise exception 'account required' using errcode = '42501'; end if;
  if p_accept then
    insert into walk_sharing.profiles(id, display_name, consent_version, consent_at, account_terms_at)
      values (auth.uid(), btrim(p_name), 0, null, now())
      on conflict (id) do update set account_terms_at = coalesce(profiles.account_terms_at, excluded.account_terms_at);
  end if;
  select * into profile from walk_sharing.profiles where id = auth.uid();
  if profile.account_terms_at is not null then
    update walk_sharing.profiles set last_app_login_at = now() where id = auth.uid();
  end if;
  return jsonb_build_object('accepted', profile.account_terms_at is not null, 'name', case when profile.consent_version > 0 then profile.display_name end,
    'erased_at', extract(epoch from profile.activities_erased_at),
    'admin', exists (select 1 from walk_sharing.administrators where user_id = auth.uid()));
end;
$$;

create function public.sharing_activity_cutoff() returns double precision
language sql stable security definer set search_path = '' as $$
  select extract(epoch from p.activities_erased_at)::double precision from walk_sharing.profiles p where p.id = auth.uid();
$$;

create or replace function public.sharing_put_walk(p_dog uuid, p_id uuid, p_ciphertext text,
  p_elapsed integer, p_distance integer, p_started timestamptz default null, p_ended timestamptz default null)
returns boolean language plpgsql security definer set search_path = '' as $$
declare
  previous walk_sharing.walks%rowtype;
  first_walk uuid;
  erased timestamptz;
begin
  select activities_erased_at into erased from walk_sharing.profiles where id = auth.uid() for key share;
  perform walk_sharing.require_member(p_dog);
  perform 1 from walk_sharing.dogs where id = p_dog for update;
  select * into previous from walk_sharing.walks where dog_id = p_dog and id = p_id;
  if found then
    if previous.author is distinct from auth.uid() then
      raise exception 'walk unavailable' using errcode = '42501';
    end if;
    return previous.deleted_at is null;
  end if;
  if erased is not null and (p_ended is null or p_ended <= erased) then return false; end if;
  if p_ciphertext is null then raise exception 'missing ciphertext' using errcode = '22023'; end if;

  if p_started < p_ended and p_distance > 0 then
    select w.id into first_walk
    from walk_sharing.walks w
    where w.dog_id = p_dog and w.deleted_at is null and w.duplicate_of is null
      and w.author <> auth.uid() and w.started_at < p_ended and w.ended_at > p_started
      and least(w.distance_meters, p_distance) * 4::bigint >= greatest(w.distance_meters, p_distance) * 3::bigint
      and least(w.ended_at, p_ended) - greatest(w.started_at, p_started)
        >= greatest(w.ended_at - w.started_at, p_ended - p_started) * 0.75
      and not exists (
        select 1 from walk_sharing.walks mine
        where mine.dog_id = w.dog_id and mine.duplicate_of = w.id and mine.author = auth.uid() and mine.deleted_at is null
      )
    order by w.uploaded_at, w.id limit 1;
  end if;

  insert into walk_sharing.walks
    (id, dog_id, author, ciphertext, elapsed_seconds, distance_meters, started_at, ended_at, duplicate_of)
    values (p_id, p_dog, auth.uid(), p_ciphertext, p_elapsed, p_distance, p_started, p_ended, first_walk);
  if first_walk is not null then
    -- Publish the original again so the second author loses the now-hidden copy.
    update walk_sharing.walks set duplicate_of = null where dog_id = p_dog and id = first_walk;
  end if;
  return true;
end;
$$;

-- Installed clients may keep publishing through the original RPC. Require the recording date
-- after a bulk erasure; the updated RPC supplies it while reusing the existing route checks.
alter function public.discovery_submit(uuid,text,integer,jsonb,text[]) set schema walk_discovery;
revoke all on function walk_discovery.discovery_submit(uuid,text,integer,jsonb,text[]) from public, anon, authenticated;

create function public.discovery_submit(p_walk uuid, p_description text, p_distance integer,
  p_segments jsonb, p_photos text[], p_ended timestamptz default null) returns uuid
language plpgsql security definer set search_path = '' as $$
declare erased timestamptz;
begin
  select activities_erased_at into erased from walk_sharing.profiles where id = auth.uid() for key share;
  if erased is not null and (p_ended is null or p_ended <= erased) then
    raise exception 'walk erased' using errcode = '42501';
  end if;
  return walk_discovery.discovery_submit(p_walk, p_description, p_distance, p_segments, p_photos);
end;
$$;

create table walk_discovery.parks (
  id text primary key,
  original_photos smallint not null check (original_photos between 0 and 5)
);

insert into walk_discovery.parks(id, original_photos) values
  ('way/1301550709', 0),
  ('way/1432779928', 0),
  ('way/699075230', 2),
  ('way/1435676753', 0),
  ('way/356987949', 0),
  ('way/238298986', 0),
  ('way/432641224', 0),
  ('way/1475597967', 0),
  ('way/1263261652', 0),
  ('way/239044671', 0),
  ('way/1089663257', 0),
  ('way/1533333460', 0),
  ('way/303460070', 0),
  ('way/291530171', 0),
  ('way/1090306517', 0),
  ('way/889251198', 0),
  ('way/912531481', 0),
  ('way/975495831', 0),
  ('way/1572024577', 0),
  ('way/691374578', 0),
  ('way/1444322193', 0),
  ('way/158439239', 0),
  ('way/489583306', 0),
  ('way/485740790', 0),
  ('way/1216664565', 0),
  ('relation/11510767', 0),
  ('way/162131833', 0),
  ('way/436557765', 0),
  ('way/1488941464', 0),
  ('way/1076835541', 0),
  ('way/1550338977', 0),
  ('way/986697149', 0),
  ('way/1493119409', 0),
  ('way/432240617', 0),
  ('way/1443210346', 0),
  ('way/1091081576', 0),
  ('way/511808126', 0),
  ('way/1065933815', 0),
  ('way/1064002130', 0);

create table walk_discovery.community_posts (
  id uuid primary key default gen_random_uuid(),
  target text not null,
  route uuid references walk_discovery.routes on delete cascade,
  account uuid not null references walk_discovery.authors on delete cascade,
  note text not null check (char_length(note) <= 1200),
  photos text[] not null check (cardinality(photos) <= 5),
  status text not null default 'pending' check (status in ('pending', 'published')),
  submitted_at timestamptz not null default now()
);
create index community_posts_target on walk_discovery.community_posts(target, submitted_at desc);
create index community_posts_owner on walk_discovery.community_posts(account);
create table walk_discovery.community_ratings (
  target text,
  route uuid references walk_discovery.routes on delete cascade,
  account uuid references walk_sharing.profiles on delete cascade,
  stars smallint not null check (stars between 1 and 5),
  primary key (target, account)
);
create index community_ratings_owner on walk_discovery.community_ratings(account);
create table walk_discovery.community_reports (
  post uuid references walk_discovery.community_posts on delete cascade,
  reporter uuid references walk_sharing.profiles on delete cascade,
  primary key (post, reporter)
);
alter table walk_discovery.parks enable row level security;
alter table walk_discovery.community_posts enable row level security;
alter table walk_discovery.community_ratings enable row level security;
alter table walk_discovery.community_reports enable row level security;
revoke all on walk_discovery.parks, walk_discovery.community_posts, walk_discovery.community_ratings,
  walk_discovery.community_reports from public, anon, authenticated;

create function walk_discovery.community_target(p_target text, p_lock boolean)
returns table(route_id uuid, photo_limit integer, original_count integer)
language plpgsql security definer set search_path = '' as $$
begin
  if not exists (select 1 from walk_sharing.profiles where id = auth.uid() and account_terms_at is not null) then
    raise exception 'accepted app terms required' using errcode = '42501';
  end if;
  if p_target ~ '^park:(node|way|relation)/[0-9]+$' then
    if p_lock then perform 1 from walk_discovery.parks where id = substr(p_target, 6) for update; end if;
    return query select null::uuid, 5, p.original_photos::integer
      from walk_discovery.parks p where p.id = substr(p_target, 6);
  elsif p_target ~ '^walk:[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$' then
    if p_lock then perform 1 from walk_discovery.routes where id = substr(p_target, 6)::uuid for update; end if;
    return query select r.id, case when cardinality(r.photo_jpegs) = 0 then 2 else cardinality(r.photo_jpegs) end,
      cardinality(r.photo_jpegs) from walk_discovery.routes r
      where r.id = substr(p_target, 6)::uuid and r.status = 'published';
  end if;
  if not found then raise exception 'place unavailable' using errcode = '42501'; end if;
end;
$$;
revoke all on function walk_discovery.community_target(text,boolean) from public, anon, authenticated;

create function public.discovery_community(p_target text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare capacity record;
begin
  select * into strict capacity from walk_discovery.community_target(p_target, false);
  return jsonb_build_object(
    'remaining', greatest(0, capacity.photo_limit - capacity.original_count - coalesce(
      (select sum(cardinality(photos)) from walk_discovery.community_posts where target = p_target), 0)),
    'count', (select count(*) from walk_discovery.community_ratings where target = p_target),
    'average', (select avg(stars) from walk_discovery.community_ratings where target = p_target),
    'my_stars', (select stars from walk_discovery.community_ratings where target = p_target and account = auth.uid()),
    'entries', coalesce((select jsonb_agg(to_jsonb(p) order by p.created_at desc) from (
      select c.id, a.public_id as author_id, c.note, c.photos, c.status, c.account = auth.uid() as mine,
        extract(epoch from c.submitted_at) as created_at
      from walk_discovery.community_posts c join walk_discovery.authors a on a.account = c.account
      where c.target = p_target and (c.status = 'published' or c.account = auth.uid())
      order by cardinality(c.photos) > 0 desc, c.submitted_at desc limit 50
    ) p), '[]'::jsonb));
end;
$$;

create function public.discovery_community_rate(p_target text, p_stars integer) returns void
language plpgsql security definer set search_path = '' as $$
declare place record;
begin
  perform 1 from walk_sharing.profiles where id = auth.uid() for key share;
  select * into strict place from walk_discovery.community_target(p_target, true);
  insert into walk_discovery.community_ratings(target, route, account, stars)
    values (p_target, place.route_id, auth.uid(), p_stars)
    on conflict (target, account) do update set stars = excluded.stars;
end;
$$;

create function public.discovery_community_post(p_id uuid, p_target text, p_note text, p_photos text[]) returns void
language plpgsql security definer set search_path = '' as $$
declare
  capacity record;
  jpg text;
  pixels bytea;
begin
  perform 1 from walk_sharing.profiles where id = auth.uid() for no key update;
  select * into strict capacity from walk_discovery.community_target(p_target, true);
  if exists (select 1 from walk_discovery.community_posts where id = p_id and target = p_target and account = auth.uid()) then
    return;
  end if;
  if p_id is null or p_note is null or char_length(p_note) > 1200 or p_photos is null
    or coalesce(array_ndims(p_photos), 1) <> 1 or (btrim(p_note) = '' and cardinality(p_photos) = 0)
    or capacity.original_count + cardinality(p_photos) + coalesce(
      (select sum(cardinality(photos)) from walk_discovery.community_posts where target = p_target), 0) > capacity.photo_limit
    or (select count(*) from walk_discovery.community_posts where account = auth.uid() and status = 'pending') >= 20 then
    raise exception 'invalid contribution or remaining photo limit exceeded' using errcode = '22023';
  end if;
  foreach jpg in array p_photos loop
    if jpg is null or char_length(jpg) > 1333336 or jpg ~ '[^A-Za-z0-9+/=]' then
      raise exception 'invalid photo' using errcode = '22023';
    end if;
    pixels := decode(jpg, 'base64');
    if octet_length(pixels) > 1000000 or substring(pixels from 1 for 3) <> decode('ffd8ff','hex') then
      raise exception 'invalid JPEG or photo size' using errcode = '22023';
    end if;
  end loop;
  insert into walk_discovery.authors(account) values (auth.uid()) on conflict (account) do nothing;
  insert into walk_discovery.community_posts(id, target, route, account, note, photos)
    values (p_id, p_target, capacity.route_id, auth.uid(), btrim(p_note), p_photos);
end;
$$;

create function public.discovery_community_remove(p_id uuid) returns void
language sql security definer set search_path = '' as $$
  delete from walk_discovery.community_posts where id = p_id and account = auth.uid();
$$;

create function public.discovery_community_report(p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare selected walk_discovery.community_posts%rowtype;
begin
  select * into selected from walk_discovery.community_posts where id = p_id and status = 'published' and account <> auth.uid();
  if found then
    perform walk_discovery.community_target(selected.target, false);
    insert into walk_discovery.community_reports(post, reporter) values (p_id, auth.uid()) on conflict do nothing;
  end if;
end;
$$;

create index pending_community_posts on walk_discovery.community_posts(submitted_at) where status = 'pending';

create function public.discovery_community_queue()
returns table(id uuid, target text, note text, photo_count integer, reports bigint)
language plpgsql stable security definer set search_path = '' as $$
begin
  perform walk_sharing.require_admin();
  return query
    with reports_by_post as (
      select r.post, count(*) as count from walk_discovery.community_reports r group by r.post
    ), candidates as (
      select c.id, 0::bigint as reports, c.submitted_at
        from walk_discovery.community_posts c where c.status = 'pending'
      union all
      select c.id, r.count, c.submitted_at
        from reports_by_post r join walk_discovery.community_posts c on c.id = r.post
        where c.status = 'published'
    )
    select c.id, c.target, c.note, cardinality(c.photos), q.reports
    from (select * from candidates t order by t.reports desc, t.submitted_at, t.id limit 20) q
    join walk_discovery.community_posts c on c.id = q.id
    order by q.reports desc, q.submitted_at, c.id;
end;
$$;

create function public.discovery_community_review_photos(p_id uuid) returns text[]
language plpgsql stable security definer set search_path = '' as $$
begin
  perform walk_sharing.require_admin();
  return (select c.photos from walk_discovery.community_posts c where c.id = p_id);
end;
$$;

create function public.discovery_community_review(p_id uuid, p_approve boolean) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform walk_sharing.require_admin();
  if p_approve is null then raise exception 'decision required' using errcode = '22023'; end if;
  if p_approve then
    update walk_discovery.community_posts set status = 'published' where id = p_id;
    delete from walk_discovery.community_reports where post = p_id;
  else
    delete from walk_discovery.community_posts where id = p_id;
  end if;
end;
$$;

create function public.sharing_erase_activities() returns double precision
language plpgsql security definer set search_path = '' as $$
declare
  owner_id uuid := auth.uid();
  erased timestamptz;
begin
  -- Same ordering as sharing uploads and community submissions.
  perform 1 from walk_sharing.profiles where id = owner_id and account_terms_at is not null for update;
  if not found then raise exception 'accepted app terms required' using errcode = '42501'; end if;
  erased := clock_timestamp();
  update walk_sharing.profiles set activities_erased_at = erased where id = owner_id;
  perform 1 from walk_sharing.dogs where id in (
    select dog_id from walk_sharing.walks where author = owner_id and deleted_at is null
  ) order by id for update;
  update walk_sharing.walks set ciphertext = null, elapsed_seconds = 0, distance_meters = 0,
    started_at = null, ended_at = null, duplicate_of = null, deleted_at = erased
    where author = owner_id and deleted_at is null;
  delete from walk_discovery.routes r where r.account = owner_id;
  delete from walk_discovery.community_posts c where c.account = owner_id;
  delete from walk_discovery.community_ratings c where c.account = owner_id;
  delete from walk_discovery.community_reports where reporter = owner_id;
  delete from walk_discovery.reports where reporter = owner_id;
  return extract(epoch from erased)::double precision;
end;
$$;

create or replace function public.sharing_admin_stats() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  perform walk_sharing.require_admin();
  return (
    select jsonb_build_object(
      'accounts', (select count(*) from auth.users),
      'active_accounts', (select count(*) from walk_sharing.profiles where last_app_login_at >= now() - interval '7 days'),
      'public_routes', (select count(*) from walk_discovery.routes where status = 'published'),
      'groups', (select count(distinct dog_id) from walk_sharing.members),
      'active_groups', count(distinct dog_id) filter (where uploaded_at >= now() - interval '7 days'),
      'shared_groups', (select count(*) from (
        select dog_id from walk_sharing.walks where deleted_at is null group by dog_id having count(distinct author) > 1
      ) shared),
      'walks', count(*),
      'recent_walks', count(*) filter (where uploaded_at >= now() - interval '7 days'),
      'distance', coalesce(sum(distance_meters), 0),
      'average_elapsed', coalesce(avg(elapsed_seconds), 0)
    ) from walk_sharing.walks where deleted_at is null and duplicate_of is null
  );
end;
$$;

revoke all on function public.sharing_open_account(boolean,text), public.sharing_activity_cutoff(),
  public.sharing_erase_activities(), public.discovery_submit(uuid,text,integer,jsonb,text[],timestamptz),
  public.discovery_community(text), public.discovery_community_rate(text,integer),
  public.discovery_community_post(uuid,text,text,text[]), public.discovery_community_remove(uuid),
  public.discovery_community_report(uuid), public.discovery_community_queue(), public.discovery_community_review_photos(uuid), public.discovery_community_review(uuid,boolean)
  from public, anon, authenticated;
grant execute on function public.sharing_open_account(boolean,text), public.sharing_activity_cutoff(),
  public.sharing_erase_activities(), public.discovery_submit(uuid,text,integer,jsonb,text[],timestamptz),
  public.discovery_community(text), public.discovery_community_rate(text,integer),
  public.discovery_community_post(uuid,text,text,text[]), public.discovery_community_remove(uuid),
  public.discovery_community_report(uuid), public.discovery_community_queue(), public.discovery_community_review_photos(uuid), public.discovery_community_review(uuid,boolean)
  to authenticated;

commit;
