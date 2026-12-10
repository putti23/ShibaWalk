\set ON_ERROR_STOP on
begin;

insert into auth.users(id, raw_app_meta_data) values
 ('00000000-0000-4000-8000-000000000051', '{"provider":"apple"}'),
 ('00000000-0000-4000-8000-000000000052', '{"provider":"apple"}'),
 ('00000000-0000-4000-8000-000000000053', '{"provider":"email","shibawalk_review":true}');

set local role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-000000000051',true);
select public.sharing_profile('Opiekun A', 2);
select public.sharing_create_dog('10000000-0000-4000-8000-000000000051', repeat('a',124), repeat('b',64));
select public.sharing_dog_add('10000000-0000-4000-8000-000000000052', repeat('c',124), repeat('d',64), 'Mika', 'Lubi długie spacery.', null);
select public.sharing_dog_add('10000000-0000-4000-8000-000000000052', repeat('c',124), repeat('d',64), 'Mika', 'Lubi las.', '/9j/');
select public.sharing_dog_update('10000000-0000-4000-8000-000000000051', 'Aki', '', null);
select public.sharing_invite('10000000-0000-4000-8000-000000000052', encode(sha256(convert_to(repeat('f',44),'UTF8')),'hex'));
select public.sharing_put_walk('10000000-0000-4000-8000-000000000051',
 '20000000-0000-4000-8000-000000000051', repeat('a',40), 200, 300);
select public.sharing_put_walk('10000000-0000-4000-8000-000000000052',
 '20000000-0000-4000-8000-000000000052', repeat('a',40), 200, 300);

do $$
begin
  if jsonb_array_length(public.sharing_sync_state() -> 'groups') <> 2 then
    raise exception 'default dog or added dog missing';
  end if;
  if public.sharing_dog_profile('10000000-0000-4000-8000-000000000052') ->> 'photo' <> '/9j/' then
    raise exception 'replayed profile update lost the photo';
  end if;
  if jsonb_array_length(public.sharing_dog_feeds('[
    {"dog":"10000000-0000-4000-8000-000000000051"},
    {"dog":"10000000-0000-4000-8000-000000000052"}
  ]')) <> 2 then
    raise exception 'combined dog feeds did not return both pages';
  end if;
  if jsonb_array_length(public.sharing_dog_feeds('[
    {"dog":"10000000-0000-4000-8000-000000000052","after":0}
  ]') -> 0 -> 'page' -> 'rows') <> 1 then
    raise exception 'delta did not include the new shared walk';
  end if;
end;
$$;

select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-000000000052',true);
select public.sharing_profile('Opiekun B',2);
select public.sharing_join('10000000-0000-4000-8000-000000000052',repeat('f',44));
select public.sharing_put_walk('10000000-0000-4000-8000-000000000052',
 '20000000-0000-4000-8000-000000000053', repeat('a',40), 200, 300);
do $$
begin
  if jsonb_array_length(public.sharing_sync_state() -> 'groups') <> 1 then
    raise exception 'invitation exposed another dog';
  end if;
  if public.sharing_dog_profile('10000000-0000-4000-8000-000000000052') ->> 'name' <> 'Mika' then
    raise exception 'invited caregiver cannot see shared dog';
  end if;
  begin
    perform public.sharing_dog_profile('10000000-0000-4000-8000-000000000051');
    raise exception 'member could read the other dog profile';
  exception when insufficient_privilege then null;
  end;
  begin
    perform public.sharing_dog_update('10000000-0000-4000-8000-000000000052','Replacement','',null);
    raise exception 'non-owner changed dog profile';
  exception when insufficient_privilege then null;
  end;
end;
$$;

select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-000000000051',true);
select public.sharing_dog_remove_caregiver('10000000-0000-4000-8000-000000000052','00000000-0000-4000-8000-000000000052');
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-000000000052',true);
do $$
begin
  if jsonb_array_length(public.sharing_sync_state() -> 'groups') <> 0 then
    raise exception 'revoked profile is still listed';
  end if;
  begin
    perform public.sharing_dog_feeds('[{"dog":"10000000-0000-4000-8000-000000000052"}]');
    raise exception 'revoked member could read GPS history';
  exception when insufficient_privilege then null;
  end;
end;
$$;
select public.sharing_delete_walk('10000000-0000-4000-8000-000000000052','20000000-0000-4000-8000-000000000052');
select public.sharing_delete_walk('10000000-0000-4000-8000-000000000052','20000000-0000-4000-8000-000000000053');

reset role;
do $$
begin
  if (select count(*) from walk_sharing.walks where dog_id = '10000000-0000-4000-8000-000000000052' and deleted_at is not null) <> 1
     or not exists (select 1 from walk_sharing.walks where id = '20000000-0000-4000-8000-000000000053' and deleted_at is not null) then
    raise exception 'former caregiver deletion affected someone else or did not erase owned data';
  end if;
end;
$$;

insert into walk_discovery.authors(account,public_id)
values ('00000000-0000-4000-8000-000000000051','40000000-0000-4000-8000-000000000051');
insert into walk_discovery.routes(id,account,local_walk,description,distance_meters,latitude,longitude,segments,status)
select ('30000000-0000-4000-8000-' || lpad(number::text,12,'0'))::uuid,
 '00000000-0000-4000-8000-000000000051',gen_random_uuid(),'Test route',1000,50.1,19.9,'[]', 'published'
from generate_series(1,21) number;

insert into review_walk_sharing.profiles(id,display_name,consent_version)
values ('00000000-0000-4000-8000-000000000053','Review caregiver',2);
insert into review_walk_discovery.authors(account,public_id)
values ('00000000-0000-4000-8000-000000000053','40000000-0000-4000-8000-000000000053');
insert into review_walk_discovery.routes(id,account,local_walk,description,distance_meters,latitude,longitude,segments,status)
values ('30000000-0000-4000-8000-000000000053','00000000-0000-4000-8000-000000000053',
 gen_random_uuid(),'Review route',1000,50.1,19.9,'[]', 'published');

set local role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-000000000051',true);
select public.discovery_favorite_apply(
  (select jsonb_agg(jsonb_build_object('id','30000000-0000-4000-8000-' || lpad(n::text,12,'0'),'saved',true))
   from generate_series(1,20) n));
select public.discovery_favorite_set('30000000-0000-4000-8000-000000000021',true);
do $$
declare last_id uuid;
begin
  select id into last_id from public.discovery_favorites() offset 19;
  if last_id is distinct from '30000000-0000-4000-8000-000000000020'::uuid
     or (select count(*) from public.discovery_favorites(last_id)) <> 1 then
    raise exception 'favorites keyset pagination did not return 20 + 1';
  end if;
  if exists (select 1 from public.discovery_favorites(null,array['40000000-0000-4000-8000-000000000051'::uuid])) then
    raise exception 'blocked author still appears in favorites';
  end if;
end;
$$;

select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-000000000052',true);
do $$
begin
  if exists (select 1 from public.discovery_favorites()) then
    raise exception 'another account read private favorites';
  end if;
end;
$$;
select public.discovery_favorite_set('30000000-0000-4000-8000-000000000021',false);
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-000000000053',true);
select public.discovery_favorite_set('30000000-0000-4000-8000-000000000021',true);
select public.discovery_favorite_set('30000000-0000-4000-8000-000000000053',true);
select public.sharing_create_dog('10000000-0000-4000-8000-000000000053',repeat('a',124),repeat('b',64));
do $$
begin
  if (select count(*) from public.discovery_favorites()) <> 1 then
    raise exception 'review favorites are missing their fixture or contain production data';
  end if;
  if public.discovery_favorite_status('30000000-0000-4000-8000-000000000021') then
    raise exception 'review account favorited a production route';
  end if;
  begin
    perform public.sharing_dog_profile('10000000-0000-4000-8000-000000000052');
    raise exception 'review account read a production dog profile';
  exception when insufficient_privilege then null;
  end;
end;
$$;

select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-000000000051',true);
do $$
begin
  if not public.discovery_favorite_status('30000000-0000-4000-8000-000000000021') then
    raise exception 'another account deleted a private favorite';
  end if;
  if public.discovery_favorite_status('30000000-0000-4000-8000-000000000053') then
    raise exception 'production account could see a review favorite';
  end if;
  begin
    perform public.sharing_dog_profile('10000000-0000-4000-8000-000000000053');
    raise exception 'production account read a review dog profile';
  exception when insufficient_privilege then null;
  end;
end;
$$;
rollback;
