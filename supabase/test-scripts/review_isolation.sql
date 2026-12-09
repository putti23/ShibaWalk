\set ON_ERROR_STOP on
begin;

insert into auth.users (id, raw_app_meta_data) values
 ('00000000-0000-4000-8000-000000000021', '{"provider":"apple"}'),
 ('00000000-0000-4000-8000-000000000022', '{"provider":"apple"}'),
 ('00000000-0000-4000-8000-000000000023', '{"provider":"email","shibawalk_review":true}'),
 ('00000000-0000-4000-8000-000000000024', '{"provider":"email","shibawalk_review":true}'),
 ('00000000-0000-4000-8000-000000000025', '{"provider":"email"}');

-- Keep fixtures entirely synthetic. Deliberately reuse the same group-local walk ID.
set local role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-000000000021',true);
select public.sharing_open_account(true, 'Live owner');
select public.sharing_profile('Live owner', 2);
select public.sharing_create_dog('10000000-0000-4000-8000-000000000021', repeat('a',124), repeat('a',64));
select public.sharing_put_walk('10000000-0000-4000-8000-000000000021', '20000000-0000-4000-8000-000000000021', repeat('a',40), 200, 300);
select public.sharing_invite('10000000-0000-4000-8000-000000000021', encode(sha256(convert_to(repeat('a',44),'UTF8')),'hex'));
select set_config('test.live_route', public.discovery_submit('20000000-0000-4000-8000-000000000021', 'Live fixture', 1000,
 '[[[50.06,19.93],[50.061,19.931]]]', '{}')::text, true);

select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-000000000023',true);
select public.sharing_open_account(true, 'Review owner');
select public.sharing_profile('Review owner', 2);
select public.sharing_create_dog('10000000-0000-4000-8000-000000000023', repeat('b',124), repeat('b',64));
select public.sharing_put_walk('10000000-0000-4000-8000-000000000023', '20000000-0000-4000-8000-000000000021', repeat('b',40), 200, 300);
select public.sharing_invite('10000000-0000-4000-8000-000000000023', encode(sha256(convert_to(repeat('b',44),'UTF8')),'hex'));
select set_config('test.review_route', public.discovery_submit('20000000-0000-4000-8000-000000000021', 'Review fixture', 1000,
 '[[[50.06,19.93],[50.061,19.931]]]', '{}')::text, true);

reset role;
update walk_discovery.routes set status='published' where id=current_setting('test.live_route')::uuid;
update review_walk_discovery.routes set status='published' where id=current_setting('test.review_route')::uuid;
insert into walk_sharing.administrators (user_id) values ('00000000-0000-4000-8000-000000000021');

set local role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-000000000024',true);
select public.sharing_open_account(true, 'Review partner');
select public.sharing_profile('Review partner', 2);
select public.sharing_join('10000000-0000-4000-8000-000000000023', repeat('b',44));
select public.sharing_invite('10000000-0000-4000-8000-000000000023', encode(sha256(convert_to(repeat('c',44),'UTF8')),'hex'));
select public.sharing_put_walk('10000000-0000-4000-8000-000000000023', '20000000-0000-4000-8000-000000000024', repeat('c',40), 220, 320);
do $$
begin
  if not public.sharing_is_review()
    or (select count(*) from public.discovery_nearby(50.06,19.93,'{}')) <> 1
    or not exists (select from public.discovery_detail(current_setting('test.review_route')::uuid))
    or exists (select from public.discovery_detail(current_setting('test.live_route')::uuid))
    or not exists (select from public.sharing_walks('10000000-0000-4000-8000-000000000023',0) where ciphertext=repeat('b',40)) then
    raise exception 'review reads are not scoped or same-scope sharing failed';
  end if;
  begin
    perform public.sharing_walks('10000000-0000-4000-8000-000000000021',0);
    raise exception 'reviewer read a live group';
  exception when insufficient_privilege then null; end;
  begin
    perform public.sharing_join('10000000-0000-4000-8000-000000000021',repeat('a',44));
    raise exception 'reviewer joined a live group';
  exception when insufficient_privilege then null; end;
  begin
    perform public.sharing_admin_stats();
    raise exception 'reviewer gained admin access';
  exception when insufficient_privilege then null; end;
  begin
    perform live_rpc.discovery_nearby(50.06,19.93,'{}');
    raise exception 'reviewer called a private production RPC';
  exception when insufficient_privilege then null; end;
end;
$$;

select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-000000000022',true);
select public.sharing_open_account(true, 'Live partner');
select public.sharing_profile('Live partner', 2);
select public.sharing_join('10000000-0000-4000-8000-000000000021', repeat('a',44));
do $$
begin
  if public.sharing_is_review()
    or (select count(*) from public.discovery_nearby(50.06,19.93,'{}')) <> 1
    or not exists (select from public.discovery_detail(current_setting('test.live_route')::uuid))
    or exists (select from public.discovery_detail(current_setting('test.review_route')::uuid))
    or not exists (select from public.sharing_walks('10000000-0000-4000-8000-000000000021',0) where ciphertext=repeat('a',40)) then
    raise exception 'production reads are not scoped or same-scope sharing failed';
  end if;
  begin
    perform public.sharing_walks('10000000-0000-4000-8000-000000000023',0);
    raise exception 'production caller read a review group';
  exception when insufficient_privilege then null; end;
  begin
    perform public.sharing_join('10000000-0000-4000-8000-000000000023',repeat('c',44));
    raise exception 'production caller joined a review group';
  exception when insufficient_privilege then null; end;
  begin
    perform review_rpc.discovery_nearby(50.06,19.93,'{}');
    raise exception 'production caller accessed a private review RPC';
  exception when insufficient_privilege then null; end;
end;
$$;

select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-000000000021',true);
do $$
begin
  if (public.sharing_admin_stats()->>'accounts')::int <> 2 then
    raise exception 'demo accounts appeared in production administrator statistics';
  end if;
end;
$$;

select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-000000000023',true);
select public.sharing_join('10000000-0000-4000-8000-000000000023', repeat('c',44));
select public.sharing_erase_activities();
reset role;
do $$
begin
  if not exists (select from walk_discovery.routes where id=current_setting('test.live_route')::uuid)
     or exists (select from review_walk_discovery.routes where id=current_setting('test.review_route')::uuid)
     or not exists (select from walk_sharing.walks where id='20000000-0000-4000-8000-000000000021' and deleted_at is null)
     or exists (select from review_walk_sharing.walks where id='20000000-0000-4000-8000-000000000021' and deleted_at is null) then
    raise exception 'review erasure crossed the schema boundary';
  end if;
  if has_schema_privilege('authenticated','review_rpc','usage') or has_schema_privilege('authenticated','live_rpc','usage')
     or has_schema_privilege('authenticated','review_walk_discovery','usage')
     or has_schema_privilege('authenticated','review_walk_sharing','usage')
     or has_function_privilege('anon','public.discovery_nearby(double precision,double precision,uuid[])','execute') then
    raise exception 'API grants bypass scope';
  end if;
end;
$$;
set local role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-000000000021',true);
select public.sharing_erase_activities();
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-000000000024',true);
do $$
begin
  if not exists (select from public.sharing_walks('10000000-0000-4000-8000-000000000023',0)
                 where id='20000000-0000-4000-8000-000000000024' and not deleted) then
    raise exception 'production erasure affected a review caregiver';
  end if;
end;
$$;
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-000000000025',true);
do $$
begin
  begin
    perform public.discovery_nearby(50.06,19.93,'{}');
    raise exception 'ordinary password user gained live or review access';
  exception when insufficient_privilege then null; end;
end;
$$;
rollback;
