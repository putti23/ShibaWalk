\set ON_ERROR_STOP on
begin;

insert into auth.users (id) values
 ('00000000-0000-4000-8000-000000000001'),
 ('00000000-0000-4000-8000-000000000002'),
 ('00000000-0000-4000-8000-000000000003');

set local role authenticated;
select set_config('request.jwt.claim.sub', '00000000-0000-4000-8000-000000000001', true);
select public.sharing_profile('Test author', 2);
select set_config('test.route_near', public.discovery_submit(
  '20000000-0000-4000-8000-000000000001', 'Near', 1000, '[[[50.02,19.92],[50.03,19.93]]]', '{}'
)::text, true);
select set_config('test.route_far', public.discovery_submit(
  '20000000-0000-4000-8000-000000000002', 'Far', 1500, '[[[51,20],[51.01,20.01]]]', '{}'
)::text, true);

do $$
begin
  if not exists (select 1 from public.discovery_owned('20000000-0000-4000-8000-000000000001') where status = 'pending') then
    raise exception 'author cannot see own pending submission';
  end if;
  begin
    perform public.discovery_submit('20000000-0000-4000-8000-000000000003', 'Invalid geometry', 1000,
      '[[[50.02,19.92,123],[50.03,19.93]]]', '{}');
    raise exception 'route included extra GPS metadata';
  exception when invalid_parameter_value then null;
  end;
  begin
    perform public.discovery_submit('20000000-0000-4000-8000-000000000003', 'Oversized image', 1000,
      '[[[50.02,19.92],[50.03,19.93]]]',
      array[replace(encode(decode('ffd8ff','hex') || decode(repeat('00',1000001),'hex'),'base64'), E'\n','')]);
    raise exception 'image over 1 MB accepted';
  exception when invalid_parameter_value then null;
  end;
end;
$$;

set local role anon;
select set_config('request.jwt.claim.sub', '', true);
do $$
begin
  if has_schema_privilege('anon','walk_discovery','usage') then raise exception 'public table access exposed'; end if;
  if has_function_privilege('anon', 'public.discovery_detail(uuid)', 'execute')
     or has_function_privilege('anon', 'public.discovery_nearby(double precision,double precision,uuid[])', 'execute') then
    raise exception 'anonymous discovery allowed';
  end if;
  begin
    perform public.discovery_submit('20000000-0000-4000-8000-000000000003', 'Anonymous', 1000,
      '[[[50.02,19.92],[50.03,19.93]]]', '{}');
    raise exception 'anonymous submit allowed';
  exception when insufficient_privilege then null;
  end;
end;
$$;

set local role authenticated;
select set_config('request.jwt.claim.sub', '00000000-0000-4000-8000-000000000002', true);
select public.sharing_profile('Different caregiver', 2);
select public.discovery_remove('20000000-0000-4000-8000-000000000001');
do $$
begin
  if exists (select 1 from public.discovery_detail(current_setting('test.route_near')::uuid)) then
    raise exception 'other author could access pending submission';
  end if;
  begin
    perform public.discovery_review(current_setting('test.route_near')::uuid, true);
    raise exception 'other caregiver gained approval power';
  exception when insufficient_privilege then null;
  end;
end;
$$;

reset role;
insert into walk_sharing.administrators(user_id) values ('00000000-0000-4000-8000-000000000003');
set local role authenticated;
select set_config('request.jwt.claim.sub', '00000000-0000-4000-8000-000000000003', true);
select public.discovery_review(current_setting('test.route_near')::uuid, true);
select public.discovery_review(current_setting('test.route_far')::uuid, true);

set local role authenticated;
select set_config('request.jwt.claim.sub', '00000000-0000-4000-8000-000000000002', true);
do $$
declare author uuid;
begin
  if (select id from public.discovery_nearby(50.02,19.92,'{}') limit 1) is distinct from current_setting('test.route_near')::uuid then
    raise exception 'published walks are not ranked by distance';
  end if;
  select author_id into strict author from public.discovery_detail(current_setting('test.route_near')::uuid);
  if exists (select 1 from public.discovery_nearby(50.02,19.92,array[author])) then
    raise exception 'blocked author still appears';
  end if;
end;
$$;

set local role authenticated;
select set_config('request.jwt.claim.sub', '00000000-0000-4000-8000-000000000002', true);
select public.discovery_report(current_setting('test.route_near')::uuid, 'privacy');
select public.discovery_report(current_setting('test.route_near')::uuid, 'privacy');
select set_config('request.jwt.claim.sub', '00000000-0000-4000-8000-000000000003', true);
do $$
begin
  if (select reports from public.discovery_review_queue() where id = current_setting('test.route_near')::uuid) is distinct from 1::bigint then
    raise exception 'reports did not reach moderation or a duplicate was accepted';
  end if;
end;
$$;
select public.discovery_review(current_setting('test.route_near')::uuid, false);
set local role authenticated;
select set_config('request.jwt.claim.sub', '00000000-0000-4000-8000-000000000002', true);
do $$
begin
  if exists (select 1 from public.discovery_detail(current_setting('test.route_near')::uuid)) then
    raise exception 'removed public route remains visible';
  end if;
end;
$$;

reset role;
delete from auth.users where id = '00000000-0000-4000-8000-000000000001';
set local role authenticated;
select set_config('request.jwt.claim.sub', '00000000-0000-4000-8000-000000000002', true);
do $$
begin
  if exists (select 1 from public.discovery_detail(current_setting('test.route_far')::uuid)) then
    raise exception 'account erasure left a public route behind';
  end if;
end;
$$;
rollback;
