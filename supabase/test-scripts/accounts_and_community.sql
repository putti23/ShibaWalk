\set ON_ERROR_STOP on
begin;

insert into auth.users (id) values
 ('00000000-0000-4000-8000-000000000001'),
 ('00000000-0000-4000-8000-000000000002'),
 ('00000000-0000-4000-8000-000000000003');

set local role authenticated;
select set_config('request.jwt.claim.sub', '00000000-0000-4000-8000-000000000001', true);
do $$
begin
  if public.sharing_open_account(false, 'Caregiver')->>'accepted' <> 'false' then
    raise exception 'account opened without agreeing to terms';
  end if;
  begin
    perform public.discovery_community_rate('park:way/1301550709', 5);
    raise exception 'terms were not enforced';
  exception when insufficient_privilege then null;
  end;
end;
$$;
select public.sharing_open_account(true, 'First caregiver');
select public.sharing_open_account(false, 'Unexpected new name');

reset role;
do $$
begin
  if not exists (select 1 from walk_sharing.profiles where display_name = 'First caregiver'
      and consent_version = 0 and consent_at is null and account_terms_at is not null and last_app_login_at is not null) then
    raise exception 'app terms affected the separate sharing consent';
  end if;
end;
$$;
set local role authenticated;
select public.sharing_profile('First caregiver', 2);
select public.sharing_create_dog('10000000-0000-4000-8000-000000000001', repeat('a',124), repeat('a',64));
select public.sharing_put_walk('10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000004',
  repeat('a',40), 120, 400, now() - interval '3 minutes', now() - interval '1 minute');
select set_config('test.nophoto', public.discovery_submit(
  '20000000-0000-4000-8000-000000000001', 'No photos', 1000, '[[[50.02,19.92],[50.03,19.93]]]', '{}'
)::text, true);
select set_config('test.hasphoto', public.discovery_submit(
  '20000000-0000-4000-8000-000000000002', 'Author photo', 1000, '[[[50.02,19.92],[50.03,19.93]]]', '{/9j/}'
)::text, true);

select set_config('test.park', 'park:way/1301550709', true);
select public.discovery_community_rate(current_setting('test.park'), 2);
select public.discovery_community_rate(current_setting('test.park'), 5);
select public.discovery_community_post('40000000-0000-4000-8000-000000000001', current_setting('test.park'),
  'Pending park review', '{/9j/,/9j/,/9j/,/9j/}');
select public.discovery_community_post('40000000-0000-4000-8000-000000000001', current_setting('test.park'),
  'Pending park review', '{/9j/,/9j/,/9j/,/9j/}');

select set_config('request.jwt.claim.sub', '00000000-0000-4000-8000-000000000002', true);
select public.sharing_open_account(true, 'Second caregiver');
select public.discovery_community_rate(current_setting('test.park'), 3);
select public.discovery_community_remove('40000000-0000-4000-8000-000000000001');
do $$
declare view jsonb;
begin
  view := public.discovery_community(current_setting('test.park'));
  if jsonb_array_length(view->'entries') <> 0 or (view->>'remaining')::int <> 1
    or (view->>'count')::int <> 2 or (view->>'average')::numeric <> 4 or (view->>'my_stars')::int <> 3 then
    raise exception 'duplicate rating, pending post leak, or capacity failure';
  end if;
  begin
    perform public.discovery_community_post('40000000-0000-4000-8000-000000000002', current_setting('test.park'), '', '{/9j/,/9j/}');
    raise exception 'more than five park photos accepted';
  exception when invalid_parameter_value then null;
  end;
  begin
    perform public.discovery_community_rate(current_setting('test.park'), 6);
    raise exception 'star rating beyond range accepted';
  exception when check_violation then null;
  end;
  begin
    perform public.discovery_community('walk:' || current_setting('test.nophoto'));
    raise exception 'pending route can receive public feedback';
  exception when insufficient_privilege then null;
  end;
  begin
    perform public.discovery_community_review('40000000-0000-4000-8000-000000000001', true);
    raise exception 'non-admin account gained moderation';
  exception when insufficient_privilege then null;
  end;
end;
$$;
select public.discovery_community_post('40000000-0000-4000-8000-000000000002', current_setting('test.park'),
  'Second contributor', '{/9j/}');
select public.sharing_profile('Second caregiver', 2);
select public.sharing_create_dog('10000000-0000-4000-8000-000000000002', repeat('a',124), repeat('a',64));
select public.sharing_put_walk('10000000-0000-4000-8000-000000000002', '20000000-0000-4000-8000-000000000003',
  repeat('b',40), 120, 400, now() - interval '3 minutes', now() - interval '1 minute');

select set_config('request.jwt.claim.sub', '00000000-0000-4000-8000-000000000003', true);
select public.sharing_open_account(true, 'Moderator');
reset role;
insert into walk_sharing.administrators(user_id) values ('00000000-0000-4000-8000-000000000003');
set local role authenticated;
select public.discovery_review(current_setting('test.nophoto')::uuid, true);
select public.discovery_review(current_setting('test.hasphoto')::uuid, true);
select public.discovery_community_review('40000000-0000-4000-8000-000000000001', true);
select public.discovery_community_review('40000000-0000-4000-8000-000000000002', true);

reset role;
select set_config('request.jwt.claim.sub', '', true);
do $$
begin
  if has_table_privilege('authenticated', 'walk_discovery.community_posts', 'select')
    or has_function_privilege('anon', 'public.discovery_community(text)', 'execute')
    or has_function_privilege('anon', 'public.sharing_erase_activities()', 'execute') then
    raise exception 'private tables or operations are exposed';
  end if;
end;
$$;

set local role authenticated;
select set_config('request.jwt.claim.sub', '00000000-0000-4000-8000-000000000002', true);
select public.discovery_community_post('40000000-0000-4000-8000-000000000003', 'walk:' || current_setting('test.nophoto'),
  '', '{/9j/,/9j/}');
select public.discovery_community_post('40000000-0000-4000-8000-000000000004', 'walk:' || current_setting('test.hasphoto'),
  'Comments are allowed on a route with original photos', '{}');
select public.discovery_community_report('40000000-0000-4000-8000-000000000001');
select public.discovery_community_report('40000000-0000-4000-8000-000000000001');
do $$
begin
  if jsonb_array_length(public.discovery_community(current_setting('test.park'))->'entries') <> 2 then
    raise exception 'approved park content not visible';
  end if;
  begin
    perform public.discovery_community_post('40000000-0000-4000-8000-000000000005', 'walk:' || current_setting('test.hasphoto'), '', '{/9j/}');
    raise exception 'additional photo allowed where the original author added one';
  exception when invalid_parameter_value then null;
  end;
  begin
    perform public.discovery_community_post('40000000-0000-4000-8000-000000000005', 'walk:' || current_setting('test.nophoto'), '', '{/9j/}');
    raise exception 'third walk photo accepted';
  exception when invalid_parameter_value then null;
  end;
end;
$$;

select set_config('request.jwt.claim.sub', '00000000-0000-4000-8000-000000000003', true);
do $$
begin
  if (select reports from public.discovery_community_queue() where id = '40000000-0000-4000-8000-000000000001') <> 1 then
    raise exception 'report deduplication failed';
  end if;
  if (public.sharing_admin_stats()->>'active_accounts')::int <> 3 then raise exception 'active login count is incorrect'; end if;
end;
$$;
select set_config('request.jwt.claim.sub', '00000000-0000-4000-8000-000000000001', true);
select public.sharing_erase_activities();
do $$
begin
  if public.sharing_activity_cutoff() is null or public.sharing_open_account(false, 'First caregiver')->>'accepted' <> 'true' then
    raise exception 'activity erasure removed account or missed cutoff';
  end if;
  if public.sharing_put_walk('10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000005',
                   repeat('c',40), 120, 400, now() - interval '3 minutes', now() - interval '1 minute') then
    raise exception 'old activity could be uploaded after erasure';
  end if;
  begin
    perform public.discovery_submit('20000000-0000-4000-8000-000000000001', 'Deleted route', 1000,
      '[[[50.02,19.92],[50.03,19.93]]]', '{}', now() - interval '1 minute');
    raise exception 'old public route resurfaced after erasure';
  exception when insufficient_privilege then null;
  end;
  if exists (select 1 from public.discovery_mine()) then raise exception 'public routes survived erasure'; end if;
end;
$$;
reset role;
do $$
begin
  if not exists (select 1 from walk_sharing.walks where id = '20000000-0000-4000-8000-000000000003' and deleted_at is null)
    or not exists (select 1 from walk_sharing.walks where id = '20000000-0000-4000-8000-000000000004' and deleted_at is not null and ciphertext is null)
    or not exists (select 1 from walk_discovery.community_posts where id = '40000000-0000-4000-8000-000000000002')
    or (select count(*) from walk_discovery.community_ratings) <> 1 then
    raise exception 'erasure affected another account or retained own material';
  end if;
end;
$$;

rollback;
