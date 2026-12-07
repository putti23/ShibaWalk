begin;

-- Keep the initial search spatial. The API takes the center, not a client-provided radius.
create index visible_route_start_gist on walk_discovery.routes
  using gist (point(longitude, latitude)) where status = 'published';

create function walk_discovery.route_candidates(p_lat double precision, p_lon double precision)
returns table(id uuid, account uuid, description text, distance_meters integer,
              latitude double precision, longitude double precision)
language sql stable as $$
  with angular as (
    select degrees(10000.0 / 6371000.0) as lat_delta, 10000.0 / 6371000.0 as delta
    where p_lat between -90 and 90 and p_lon between -180 and 180
  ), limits as (
    select greatest(-90, p_lat - lat_delta) as south, least(90, p_lat + lat_delta) as north,
      case when abs(p_lat) + lat_delta >= 90 then 180.0
           else degrees(asin(least(1.0, sin(delta) / cos(radians(p_lat))))) end as lon_delta
    from angular
  ), boxes as (
    select box(point(case when lon_delta = 180 then -180 else greatest(-180, p_lon - lon_delta) end, south),
               point(case when lon_delta = 180 then 180 else least(180, p_lon + lon_delta) end, north)) as area from limits
    union all
    select box(point(p_lon - lon_delta + 360, south), point(180, north)) from limits
      where p_lon - lon_delta < -180 and lon_delta < 180
    union all
    select box(point(-180, south), point(p_lon + lon_delta - 360, north)) from limits
      where p_lon + lon_delta > 180 and lon_delta < 180
  )
  select r.id, r.account, r.description, r.distance_meters, r.latitude, r.longitude
  from boxes b join walk_discovery.routes r on point(r.longitude, r.latitude) <@ b.area
  where r.status = 'published';
$$;
revoke all on function walk_discovery.route_candidates(double precision,double precision) from public, anon, authenticated;

create or replace function public.discovery_nearby(p_lat double precision, p_lon double precision, p_blocked uuid[])
returns table(id uuid, author_id uuid, description text, distance_meters integer, latitude double precision,
              longitude double precision, meters_away double precision)
language sql stable security definer set search_path = '' as $$
  with nearby as (
    select r.id, a.public_id, r.description, r.distance_meters, r.latitude, r.longitude,
      12742000 * asin(sqrt(least(1, power(sin(radians(r.latitude - p_lat) / 2), 2)
          + cos(radians(p_lat)) * cos(radians(r.latitude)) * power(sin(radians(r.longitude - p_lon) / 2), 2)))) as meters
    from walk_discovery.route_candidates(p_lat, p_lon) r join walk_discovery.authors a on a.account = r.account
    where not (a.public_id = any(coalesce(p_blocked[1:300], '{}')))
  )
  select id, public_id, description, distance_meters, latitude, longitude, meters
  from nearby where meters <= 10000 order by meters, id limit 10;
$$;

-- These are the latest five visible entries in a single request. A cursor can load older entries
-- independently of the forward revision used for changes, including removals and duplicate updates.
create index current_group_walks_by_revision on walk_sharing.walks(dog_id, revision desc)
  where deleted_at is null;
create index live_duplicate_by_author on walk_sharing.walks(dog_id, duplicate_of, author)
  where deleted_at is null and duplicate_of is not null;

create function public.sharing_walks_page(p_dog uuid, p_before bigint default null) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare head bigint;
begin
  perform walk_sharing.require_member(p_dog);
  select revision into head from walk_sharing.dogs where id = p_dog;
  return (
    with visible as materialized (
      select w.id, w.dog_id, w.author, w.ciphertext, w.revision, w.duplicate_of
      from walk_sharing.walks w
      where w.dog_id = p_dog and w.deleted_at is null and w.revision <= head
        and (p_before is null or w.revision < p_before)
        and (w.author = auth.uid() or (w.duplicate_of is null and not exists (
          select 1 from walk_sharing.walks mine
          where mine.dog_id = w.dog_id and mine.duplicate_of = w.id and mine.author = auth.uid() and mine.deleted_at is null
        )))
      order by w.revision desc limit 6
    ), page as (
      select w.id, w.dog_id, w.author, p.display_name, w.ciphertext, w.revision, false as deleted,
        false as hidden, w.duplicate_of is not null as duplicate
      from (select * from visible order by revision desc limit 5) w
      join walk_sharing.profiles p on p.id = w.author
    )
    select jsonb_build_object('head', head,
      'older_before', case when (select count(*) from visible) = 6 then min(revision) end,
      'rows', coalesce(jsonb_agg(to_jsonb(page) order by revision desc), '[]'::jsonb))
    from page
  );
end;
$$;

create function public.sharing_sync_state() returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'erased_at', public.sharing_activity_cutoff(),
    'admin', public.sharing_is_admin(),
    'groups', coalesce((select jsonb_agg(to_jsonb(g) order by g.personal desc, g.id) from public.sharing_groups() g), '[]'::jsonb));
$$;
-- Each outcome is independent so a rejected record does not prevent other valid uploads.
create function public.sharing_put_walk_batch(p_records jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  item record;
  uploaded boolean;
  results jsonb := '[]'::jsonb;
begin
  if auth.uid() is null then raise exception 'account required' using errcode = '42501'; end if;
  if p_records is null or jsonb_typeof(p_records) <> 'array' or jsonb_array_length(p_records) not between 1 and 5
    or pg_column_size(p_records) > 8500000 then
    raise exception 'invalid upload batch' using errcode = '22023';
  end if;
  -- Single-walk writes hold the profile then dog lock. Lock all affected dogs in the same order as erasure.
  perform 1 from walk_sharing.profiles where id = auth.uid() for key share;
  perform 1 from walk_sharing.dogs d join walk_sharing.members m on m.dog_id = d.id and m.user_id = auth.uid()
    where d.id in (select dog from jsonb_to_recordset(p_records) as record(dog uuid)) order by d.id for update of d;
  for item in select * from jsonb_to_recordset(p_records) as record(
    id uuid, dog uuid, ciphertext text, elapsed integer, distance integer,
    started timestamptz, ended timestamptz, historical boolean
  )
  loop
    begin
      if item.historical then
        uploaded := public.sharing_put_historical_walk(item.dog, item.id, item.ciphertext, item.elapsed,
          item.distance, item.started, item.ended);
      else
        uploaded := public.sharing_put_walk(item.dog, item.id, item.ciphertext, item.elapsed,
          item.distance, item.started, item.ended);
      end if;
    exception when data_exception or integrity_constraint_violation or insufficient_privilege then
      uploaded := null;
    end;
    results := results || jsonb_build_array(jsonb_build_object('id', item.id, 'uploaded', uploaded));
  end loop;
  return results;
end;
$$;

revoke all on function public.sharing_walks_page(uuid,bigint), public.sharing_sync_state(),
  public.sharing_put_walk_batch(jsonb) from public, anon, authenticated;
grant execute on function public.sharing_walks_page(uuid,bigint), public.sharing_sync_state(),
  public.sharing_put_walk_batch(jsonb) to authenticated;

commit;
