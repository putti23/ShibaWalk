\set ON_ERROR_STOP on
begin;

insert into auth.users (id) values ('00000000-0000-4000-8000-000000000001'), ('00000000-0000-4000-8000-000000000002');
insert into walk_sharing.profiles(id, display_name, consent_version) values
  ('00000000-0000-4000-8000-000000000001', 'Query-budget fixture', 2);
insert into walk_discovery.authors(account) values ('00000000-0000-4000-8000-000000000001');

-- Spread synthetic starts across the globe. This catches a return to a global distance sort.
insert into walk_discovery.routes(account, local_walk, description, distance_meters, latitude, longitude, segments, status)
select '00000000-0000-4000-8000-000000000001', gen_random_uuid(), 'Distant fixture', 1500, lat, lon, '[]', 'published'
from generate_series(-85, 85) lat cross join generate_series(-179, 179) lon;

insert into walk_discovery.routes(account, local_walk, description, distance_meters, latitude, longitude, segments, status)
select '00000000-0000-4000-8000-000000000001', gen_random_uuid(), 'Nearby route', 1400,
  50.0616 + n * 0.0001, 19.9383, '[]', 'published' from generate_series(1, 15) n;
insert into walk_discovery.routes(account, local_walk, description, distance_meters, latitude, longitude, segments, status)
values
  ('00000000-0000-4000-8000-000000000001', gen_random_uuid(), 'Corner outside circle', 1400, 50.143, 20.065, '[]', 'published'),
  ('00000000-0000-4000-8000-000000000001', gen_random_uuid(), 'Date line crossing', 1400, 3.5, -179.99, '[]', 'published'),
  ('00000000-0000-4000-8000-000000000001', gen_random_uuid(), 'North pole crossing', 1400, 89.99, -165, '[]', 'published');
analyze walk_discovery.routes;
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-000000000001',true);

do $$
declare plan json;
begin
  execute 'explain (format json) select * from walk_discovery.route_candidates(50.0616, 19.9383)' into plan;
  if plan::text not like '%visible_route_start_gist%' then
    raise exception 'Nearby candidate plan must use the spatial index: %', plan;
  end if;
  if (select count(*) from public.discovery_nearby(50.0616, 19.9383, '{}')) <> 10
    or exists (select 1 from public.discovery_nearby(50.0616, 19.9383, '{}') where meters_away > 10000)
    or exists (select 1 from public.discovery_nearby(40.54, 60.54, '{}'))
    or not exists (select 1 from public.discovery_nearby(3.5, 179.99, '{}') where description = 'Date line crossing')
    or not exists (select 1 from public.discovery_nearby(89.99, 155, '{}') where description = 'North pole crossing') then
    raise exception 'Nearby routes exceeded the page or radius, or failed at the date line or pole';
  end if;
  if exists (select 1 from public.discovery_nearby(50.15, 20.155, '{}') where meters_away > 10000) then
    raise exception 'bounding-box corner escaped the distance predicate';
  end if;
end;
$$;

set local role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-000000000001',true);
select public.sharing_create_dog('10000000-0000-4000-8000-000000000001', repeat('a',124), repeat('a',64));
select public.sharing_put_walk('10000000-0000-4000-8000-000000000001', gen_random_uuid(), repeat('z',40), 200, 300)
  from generate_series(1, 12);

do $$
declare
  dog constant uuid := '10000000-0000-4000-8000-000000000001';
  first_page jsonb := public.sharing_walks_page(dog);
  next_page jsonb := public.sharing_walks_page(dog, (first_page->>'older_before')::bigint);
  last_page jsonb := public.sharing_walks_page(dog, (next_page->>'older_before')::bigint);
begin
  if jsonb_array_length(first_page->'rows') <> 5 or jsonb_array_length(next_page->'rows') <> 5
    or jsonb_array_length(last_page->'rows') <> 2 or last_page->>'older_before' is not null
    or first_page->'rows'->0->>'ciphertext' <> repeat('z',40)
    or (next_page->'rows'->0->>'revision')::bigint >= (first_page->'rows'->4->>'revision')::bigint
    or (select count(*) from public.sharing_walks(dog, 0)) <> 10
    or exists (select 1 from public.sharing_walks(dog, (first_page->>'head')::bigint)) then
    raise exception 'Group feed exceeded its limit, lost full entries, or repeated rows across cursors';
  end if;
end;
$$;
do $$
declare
  dog constant uuid := '10000000-0000-4000-8000-000000000001';
  batch jsonb;
  outcomes jsonb;
begin
  select jsonb_agg(jsonb_build_object('id', gen_random_uuid(), 'dog', dog, 'ciphertext', repeat('z',40),
    'elapsed', 200, 'distance', 300, 'historical', false)) into batch from generate_series(1,5);
  batch := jsonb_set(batch, '{1,ciphertext}', '"invalid"');
  outcomes := public.sharing_put_walk_batch(batch);
  if jsonb_array_length(outcomes) <> 5 or outcomes->0->>'uploaded' <> 'true'
    or outcomes->1->>'uploaded' is not null or outcomes->4->>'uploaded' <> 'true' then
    raise exception 'bounded batch did not preserve individual upload results';
  end if;
  begin
    perform public.sharing_put_walk_batch(batch || jsonb_build_array(batch->0));
    raise exception 'oversized upload batch accepted';
  exception when invalid_parameter_value then null;
  end;
end;
$$;
do $$
declare
  dog constant uuid := '10000000-0000-4000-8000-000000000001';
  fresh constant uuid := '40000000-0000-4000-8000-000000000011';
  old constant uuid := '40000000-0000-4000-8000-000000000012';
  first_page jsonb;
  next_page jsonb;
  start_revision bigint;
begin
  start_revision := (public.sharing_walks_history(dog)->>'head')::bigint;
  perform public.sharing_put_walk(dog, fresh, repeat('a',5500000),100,100,now()+interval '1 hour',now()+interval '2 hours');
  perform public.sharing_put_walk(dog, old, repeat('b',5500000),100,100,now()-interval '2 days',now()-interval '1 day');
  first_page := public.sharing_walks_history(dog);
  next_page := public.sharing_walks_history(dog, (first_page->'older'->>'time')::timestamptz, (first_page->'older'->>'id')::uuid);
  if first_page->'rows'->0->>'id' is distinct from fresh::text
    or exists (select 1 from jsonb_array_elements(first_page->'rows') r where r->>'id' = old::text)
    or jsonb_array_length(first_page->'rows') <> 5 or jsonb_array_length(next_page->'rows') <> 5 then
    raise exception 'history is ordered by import or revision instead of workout date';
  end if;
  if (select count(*) from public.sharing_walks(dog, start_revision)) <> 1
    or (select count(*) from public.sharing_walks(dog, start_revision+1)) <> 1 then
    raise exception 'response byte cap dropped a change or returned an oversized page';
  end if;
end;
$$;
-- Simulate one legacy row accepted before ciphertext validation was tightened.
reset role;
insert into walk_sharing.walks(id, dog_id, author, ciphertext, elapsed_seconds, distance_meters)
values ('40000000-0000-4000-8000-000000000013','10000000-0000-4000-8000-000000000001',
  '00000000-0000-4000-8000-000000000001', repeat('ą',5500000),100,100);
set local role authenticated;
do $$
declare
  dog constant uuid := '10000000-0000-4000-8000-000000000001';
  old constant uuid := '40000000-0000-4000-8000-000000000013';
  after_legacy bigint;
begin
  after_legacy := (public.sharing_walks_history(dog)->>'head')::bigint;
  perform public.sharing_put_walk(dog, gen_random_uuid(), repeat('z',40), 200, 300);
  if (select count(*) from public.sharing_walks(dog, after_legacy-1)) <> 2
    or not exists (select 1 from public.sharing_walks(dog, after_legacy-1) where id = old and ciphertext is null) then
    raise exception 'malformed legacy ciphertext stalled the cursor or escaped the response bound';
  end if;
  begin
    perform public.sharing_put_walk(dog, gen_random_uuid(), repeat('ą',40), 200, 300);
    raise exception 'non-Base64 ciphertext was accepted';
  exception when invalid_parameter_value then null;
  end;
end;
$$;
-- Exercise the read budget with real TOAST storage and high-variety valid Base64.
select set_config('test.perf_after', (public.sharing_walks_history('10000000-0000-4000-8000-000000000001')->>'head'), true);
reset role;
with payload as materialized (
  select string_agg(md5(n::text), '' order by n) as value from generate_series(1,170000) n
)
insert into walk_sharing.walks(id, dog_id, author, ciphertext, elapsed_seconds, distance_meters)
select gen_random_uuid(), '10000000-0000-4000-8000-000000000001',
  '00000000-0000-4000-8000-000000000001', payload.value, 100, 100
from payload cross join generate_series(1,10);
set local role authenticated;
set local statement_timeout = '8s';
do $$
begin
  if (select count(*) from public.sharing_walks('10000000-0000-4000-8000-000000000001',
      current_setting('test.perf_after')::bigint)) <> 1 then
    raise exception 'large pages were rejected or read past the response budget';
  end if;
end;
$$;
set local statement_timeout = 0;
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-000000000002',true);
do $$
begin
  begin
    perform public.sharing_walks_history('10000000-0000-4000-8000-000000000001');
    raise exception 'history cursor exposed another group';
  exception when insufficient_privilege then null;
  end;
end;
$$;

rollback;
\echo 'Spatial index, nearby radius, response limits and group pagination passed.'
