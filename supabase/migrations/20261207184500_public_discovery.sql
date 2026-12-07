begin;

create schema walk_discovery;
revoke all on schema walk_discovery from public, anon, authenticated;

create table walk_discovery.authors (
  account uuid primary key references walk_sharing.profiles(id) on delete cascade,
  public_id uuid not null unique default gen_random_uuid()
);

create table walk_discovery.routes (
  id uuid primary key default gen_random_uuid(),
  account uuid not null references walk_discovery.authors(account) on delete cascade,
  local_walk uuid not null,
  description text not null check (char_length(btrim(description)) between 1 and 1200),
  distance_meters integer not null check (distance_meters between 1 and 1000000),
  latitude double precision not null check (latitude between -90 and 90),
  longitude double precision not null check (longitude between -180 and 180),
  segments jsonb not null,
  photo_jpegs text[] not null default '{}',
  status text not null default 'pending' check (status in ('pending', 'published', 'rejected')),
  submitted_at timestamptz not null default now(),
  unique (account, local_walk)
);
create index visible_route_start on walk_discovery.routes(latitude, longitude) where status = 'published';

create table walk_discovery.reports (
  route uuid references walk_discovery.routes(id) on delete cascade,
  reporter uuid references walk_sharing.profiles(id) on delete cascade,
  reason text not null check (reason in ('privacy', 'abuse', 'inaccurate')),
  primary key (route, reporter)
);

alter table walk_discovery.authors enable row level security;
alter table walk_discovery.routes enable row level security;
alter table walk_discovery.reports enable row level security;
revoke all on all tables in schema walk_discovery from public, anon, authenticated;

create function public.discovery_submit(p_walk uuid, p_description text, p_distance integer,
  p_segments jsonb, p_photos text[]) returns uuid
language plpgsql security definer set search_path = '' as $$
declare
  route_id uuid;
  segment jsonb;
  point jsonb;
  jpg text;
  pixels bytea;
  total_points integer := 0;
  start_lat double precision;
  start_lon double precision;
begin
  if not exists (select 1 from walk_sharing.profiles where id = auth.uid()) then
    raise exception 'caregiver account required' using errcode = '42501';
  end if;
  if p_walk is null or p_segments is null or jsonb_typeof(p_segments) <> 'array'
    or pg_column_size(p_segments) > 400000 or p_photos is null or coalesce(array_ndims(p_photos),1) <> 1
    or cardinality(p_photos) > 2 then
    raise exception 'invalid route or photo count' using errcode = '22023';
  end if;
  for segment in select value from jsonb_array_elements(p_segments) loop
    if jsonb_typeof(segment) <> 'array' or jsonb_array_length(segment) < 2 then
      raise exception 'invalid route segment' using errcode = '22023';
    end if;
    total_points := total_points + jsonb_array_length(segment);
    if total_points > 4000 then raise exception 'too many points' using errcode = '22023'; end if;
    for point in select value from jsonb_array_elements(segment) loop
      -- Only the geometry is public. Reject timestamps, extra metadata and invalid coordinates.
      if jsonb_typeof(point) <> 'array' or jsonb_array_length(point) <> 2
        or jsonb_typeof(point->0) <> 'number' or jsonb_typeof(point->1) <> 'number'
        or (point->>0)::numeric not between -90 and 90 or (point->>1)::numeric not between -180 and 180 then
        raise exception 'invalid route point' using errcode = '22023';
      end if;
    end loop;
  end loop;
  if total_points < 2 then raise exception 'missing route' using errcode = '22023'; end if;
  foreach jpg in array p_photos loop
    if jpg is null or char_length(jpg) > 1333336 or jpg ~ '[^A-Za-z0-9+/=]' then
      raise exception 'invalid photo' using errcode = '22023';
    end if;
    pixels := decode(jpg, 'base64');
    if octet_length(pixels) > 1000000 or substring(pixels from 1 for 3) <> decode('ffd8ff','hex') then
      raise exception 'invalid JPEG or photo size' using errcode = '22023';
    end if;
  end loop;
  start_lat := (p_segments->0->0->>0)::double precision;
  start_lon := (p_segments->0->0->>1)::double precision;

  insert into walk_discovery.authors(account) values (auth.uid()) on conflict (account) do nothing;
  perform 1 from walk_discovery.authors a where a.account = auth.uid() for update;
  select r.id into route_id from walk_discovery.routes r where r.account = auth.uid() and r.local_walk = p_walk;
  if found then return route_id; end if;
  if (select count(*) from walk_discovery.routes where account = auth.uid()) >= 40 then
    raise exception 'public-route quota reached' using errcode = '22023';
  end if;
  insert into walk_discovery.routes(account, local_walk, description, distance_meters, latitude, longitude, segments, photo_jpegs)
  values(auth.uid(), p_walk, btrim(p_description), p_distance, start_lat, start_lon, p_segments, p_photos)
  returning id into route_id;
  return route_id;
end;
$$;

create function public.discovery_owned(p_walk uuid) returns table(id uuid, status text)
language sql stable security definer set search_path = '' as $$
  select r.id, r.status from walk_discovery.routes r
  where r.account = auth.uid() and r.local_walk = p_walk;
$$;

create function public.discovery_mine()
returns table(id uuid, local_walk uuid, description text, status text)
language sql stable security definer set search_path = '' as $$
  select r.id, r.local_walk, r.description, r.status
  from walk_discovery.routes r where r.account = auth.uid()
  order by r.submitted_at desc;
$$;

create function public.discovery_remove(p_walk uuid) returns void
language sql security definer set search_path = '' as $$
  delete from walk_discovery.routes where account = auth.uid() and local_walk = p_walk;
$$;

create function public.discovery_nearby(p_lat double precision, p_lon double precision, p_blocked uuid[])
returns table(id uuid, author_id uuid, description text, distance_meters integer, latitude double precision,
              longitude double precision, meters_away double precision)
language sql stable security definer set search_path = '' as $$
  select r.id, a.public_id, r.description, r.distance_meters, r.latitude, r.longitude,
    12742000 * asin(sqrt(least(1, power(sin(radians(r.latitude - p_lat) / 2), 2)
        + cos(radians(p_lat)) * cos(radians(r.latitude)) * power(sin(radians(r.longitude - p_lon) / 2), 2))))
  from walk_discovery.routes r join walk_discovery.authors a on a.account = r.account
  where r.status = 'published' and p_lat between -90 and 90 and p_lon between -180 and 180
    and not (a.public_id = any(coalesce(p_blocked, '{}')))
  order by 7, r.id limit 10;
$$;

create function public.discovery_detail(p_id uuid)
returns table(id uuid, author_id uuid, description text, distance_meters integer, latitude double precision,
              longitude double precision, status text, segments jsonb, photos text[])
language sql stable security definer set search_path = '' as $$
  select r.id, a.public_id, r.description, r.distance_meters, r.latitude, r.longitude, r.status, r.segments, r.photo_jpegs
  from walk_discovery.routes r join walk_discovery.authors a on a.account = r.account
  where r.id = p_id and (
    r.status = 'published' or r.account = auth.uid()
    or exists (select 1 from walk_sharing.administrators where user_id = auth.uid())
  );
$$;

create function public.discovery_report(p_id uuid, p_reason text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if not exists (select 1 from walk_sharing.profiles where id = auth.uid()) then
    raise exception 'caregiver account required' using errcode = '42501';
  end if;
  insert into walk_discovery.reports(route, reporter, reason)
    select r.id, auth.uid(), p_reason from walk_discovery.routes r
    where r.id = p_id and r.status = 'published' and r.account <> auth.uid()
    on conflict (route, reporter) do nothing;
end;
$$;

create function public.discovery_review_queue()
returns table(id uuid, description text, status text, reports bigint)
language plpgsql stable security definer set search_path = '' as $$
begin
  perform walk_sharing.require_admin();
  return query select r.id, r.description, r.status, count(p.reporter)
    from walk_discovery.routes r left join walk_discovery.reports p on p.route = r.id
    where r.status = 'pending' or (r.status = 'published' and p.route is not null)
    group by r.id order by count(p.reporter) desc, r.submitted_at limit 50;
end;
$$;

create function public.discovery_review(p_id uuid, p_approve boolean) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform walk_sharing.require_admin();
  if p_approve is null then raise exception 'decision required' using errcode = '22023'; end if;
  update walk_discovery.routes set status = case when p_approve then 'published' else 'rejected' end
  where id = p_id and status in ('pending', 'published');
  delete from walk_discovery.reports where route = p_id;
end;
$$;

revoke all on function public.discovery_submit(uuid,text,integer,jsonb,text[]), public.discovery_owned(uuid), public.discovery_mine(),
 public.discovery_remove(uuid), public.discovery_nearby(double precision,double precision,uuid[]),
 public.discovery_detail(uuid), public.discovery_report(uuid,text), public.discovery_review_queue(),
 public.discovery_review(uuid,boolean) from public, anon, authenticated;

grant execute on function public.discovery_nearby(double precision,double precision,uuid[]),
 public.discovery_detail(uuid) to anon, authenticated;
grant execute on function public.discovery_submit(uuid,text,integer,jsonb,text[]), public.discovery_owned(uuid), public.discovery_mine(),
 public.discovery_remove(uuid), public.discovery_report(uuid,text), public.discovery_review_queue(),
 public.discovery_review(uuid,boolean) to authenticated;

commit;
