\set ON_ERROR_STOP on
begin;

insert into auth.users(id, raw_app_meta_data) values
 ('00000000-0000-4000-8000-000000000081', '{"provider":"apple"}'),
 ('00000000-0000-4000-8000-000000000082', '{"provider":"apple"}'),
 ('00000000-0000-4000-8000-000000000083', '{"provider":"email","shibawalk_review":true}');

set local role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-000000000081',true);
select public.sharing_open_account(true,'Owner');
select public.sharing_profile('Owner',2);
select public.sharing_create_dog('10000000-0000-4000-8000-000000000081',repeat('a',124),repeat('a',64));
select public.sharing_dog_update('10000000-0000-4000-8000-000000000081','Aki','','/9j/');
select public.sharing_dog_add('10000000-0000-4000-8000-000000000082',repeat('b',124),repeat('b',64),'Mika','',null);
select public.sharing_put_walk('10000000-0000-4000-8000-000000000081','20000000-0000-4000-8000-000000000081',repeat('a',40),300,400);
select public.sharing_dog_archive('10000000-0000-4000-8000-000000000081');
select public.sharing_dog_archive('10000000-0000-4000-8000-000000000081');
select public.discovery_community_rate('vet:vet4u-wieliczka',4);
select public.discovery_community_rate('vet:vet4u-wieliczka',5);
select public.discovery_community_post('40000000-0000-4000-8000-000000000081','vet:vet4u-wieliczka','Synthetic review', '{}');

do $$
declare
  groups jsonb := public.sharing_sync_state()->'groups';
  reviews jsonb := public.discovery_community('vet:vet4u-wieliczka');
begin
  if not groups @> '[{"id":"10000000-0000-4000-8000-000000000081","archived":true,"primary_profile":false},
                    {"id":"10000000-0000-4000-8000-000000000082","archived":false,"primary_profile":true}]'
      or not exists (select from public.sharing_walks('10000000-0000-4000-8000-000000000081',0)) then
    raise exception 'archival failed to keep history and move the primary profile';
  end if;
  if public.sharing_dog_avatars(array['10000000-0000-4000-8000-000000000081'::uuid])->0->>'photo' is distinct from '/9j/' then
    raise exception 'owner avatar missing';
  end if;
  begin
    perform public.sharing_invite('10000000-0000-4000-8000-000000000081',repeat('c',64));
    raise exception 'an archived dog accepted an invitation';
  exception when insufficient_privilege then null;
  end;
  if reviews->>'count' is distinct from '1' or reviews->>'my_stars' is distinct from '5'
      or jsonb_array_length(reviews->'entries') <> 1 then
    raise exception 'veterinarian rating replacement or pending review incorrect';
  end if;
  begin
    perform public.sharing_dog_archive('10000000-0000-4000-8000-000000000082');
    raise exception 'the last profile was archived';
  exception when invalid_parameter_value then null;
  end;
  begin
    perform public.discovery_community_rate('vet:unknown-fixture',5);
    raise exception 'rating accepted for an unknown clinic';
  exception when insufficient_privilege then null;
  end;
end;
$$;

select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-000000000082',true);
select public.sharing_open_account(true,'Unrelated live account');
do $$
begin
  if public.sharing_dog_avatars(array['10000000-0000-4000-8000-000000000081'::uuid]) <> '[]'::jsonb then
    raise exception 'unrelated account received dog avatars';
  end if;
  begin
    perform public.sharing_dog_archive('10000000-0000-4000-8000-000000000082');
    raise exception 'non-owner archived a profile';
  exception when insufficient_privilege then null;
  end;
end;
$$;

select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-000000000083',true);
select public.sharing_open_account(true,'Review account');
do $$
begin
  if public.discovery_community('vet:vet4u-wieliczka')->>'count' is distinct from '0'
      or public.sharing_dog_avatars(array['10000000-0000-4000-8000-000000000081'::uuid]) <> '[]'::jsonb then
    raise exception 'review account saw production information';
  end if;
end;
$$;
select public.discovery_community_rate('vet:vet4u-wieliczka',1);
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-000000000081',true);
do $$
begin
  if public.discovery_community('vet:vet4u-wieliczka')->>'count' is distinct from '1'
      or public.discovery_community('vet:vet4u-wieliczka')->>'my_stars' is distinct from '5' then
    raise exception 'production rating included review data';
  end if;
end;
$$;
rollback;
