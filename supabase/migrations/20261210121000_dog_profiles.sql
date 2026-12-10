begin;

alter table walk_sharing.dogs
  add column primary_profile boolean not null default true,
  add column name text check (char_length(btrim(name)) between 1 and 35),
  add column description text not null default '' check (char_length(description) <= 160),
  add column photo_jpeg text check (case when photo_jpeg is null then true
    when octet_length(photo_jpeg) > 1333336 then false
    else substring(decode(photo_jpeg, 'base64') for 3) = decode('ffd8ff', 'hex') end);
alter table walk_sharing.dogs drop constraint dogs_creator_key;
create unique index dog_creator_primary on walk_sharing.dogs(creator) where primary_profile;
create index dog_creator_profiles on walk_sharing.dogs(creator);

create or replace function live_rpc.sharing_groups() returns table (id uuid, personal boolean, key_hash text)
language sql stable security definer set search_path = '' as $$
  select d.id, coalesce(d.creator = auth.uid(), false), d.key_hash
  from walk_sharing.members m join walk_sharing.dogs d on d.id = m.dog_id
  where m.user_id = auth.uid()
  order by coalesce(d.creator = auth.uid(), false) desc, d.primary_profile desc, d.id;
$$;

create or replace function live_rpc.sharing_sync_state() returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'erased_at', live_rpc.sharing_activity_cutoff(),
    'admin', live_rpc.sharing_is_admin(),
    'groups', coalesce((
      select jsonb_agg(jsonb_build_object('id', d.id, 'personal', coalesce(d.creator = auth.uid(), false),
        'key_hash', d.key_hash, 'primary_profile', d.primary_profile, 'name', d.name,
        'revision', d.revision) order by (d.creator = auth.uid()) desc nulls last, d.primary_profile desc, d.id)
      from walk_sharing.members m join walk_sharing.dogs d on d.id = m.dog_id
      where m.user_id = auth.uid()
    ), '[]'::jsonb));
$$;

create function live_rpc.sharing_dog_add(p_id uuid, p_admin_key text, p_key_hash text,
    p_name text, p_description text, p_photo text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if not exists (select 1 from walk_sharing.profiles where id = auth.uid()) then
    raise exception 'profile required' using errcode = '42501';
  end if;
  insert into walk_sharing.dogs (id, creator, admin_key_envelope, key_hash, primary_profile, name, description, photo_jpeg)
    values (p_id, auth.uid(), p_admin_key, p_key_hash, false, btrim(p_name), btrim(p_description), p_photo)
    on conflict (id) do update set name = excluded.name, description = excluded.description,
      photo_jpeg = excluded.photo_jpeg
    where dogs.creator = auth.uid() and dogs.admin_key_envelope = p_admin_key
      and dogs.key_hash = p_key_hash and not dogs.primary_profile;
  if not exists (select 1 from walk_sharing.dogs
    where id = p_id and creator = auth.uid() and admin_key_envelope = p_admin_key
      and key_hash = p_key_hash and not primary_profile) then
    raise exception 'dog already exists' using errcode = '42501';
  end if;
  insert into walk_sharing.members (dog_id, user_id) values (p_id, auth.uid()) on conflict do nothing;
end;
$$;

create function live_rpc.sharing_dog_update(p_id uuid, p_name text, p_description text, p_photo text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  update walk_sharing.dogs set name = btrim(p_name), description = btrim(p_description), photo_jpeg = p_photo
    where id = p_id and creator = auth.uid();
  if not found then raise exception 'dog owner required' using errcode = '42501'; end if;
end;
$$;

create function live_rpc.sharing_dog_profile(p_id uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  perform walk_sharing.require_member(p_id);
  return (
    select jsonb_build_object('name', d.name, 'description', d.description,
      'photo', d.photo_jpeg, 'caregivers', case when d.creator = auth.uid() then coalesce((
        select jsonb_agg(jsonb_build_object('id', p.id, 'name', p.display_name) order by p.display_name, p.id)
        from walk_sharing.members m join walk_sharing.profiles p on p.id = m.user_id
        where m.dog_id = p_id and m.user_id <> auth.uid()
      ), '[]'::jsonb) else '[]'::jsonb end)
    from walk_sharing.dogs d where d.id = p_id
  );
end;
$$;

create function live_rpc.sharing_dog_remove_caregiver(p_id uuid, p_user uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform 1 from walk_sharing.dogs where id = p_id and creator = auth.uid() for update;
  if not found or p_user = auth.uid() then
    raise exception 'dog owner required' using errcode = '42501';
  end if;
  delete from walk_sharing.invites where dog_id = p_id;
  delete from walk_sharing.members where dog_id = p_id and user_id = p_user;
end;
$$;

create or replace function live_rpc.sharing_delete_walk(p_dog uuid, p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform 1 from walk_sharing.profiles where id = auth.uid() for key share;
  -- Former caregivers can still erase their own existing data. The same
  -- result is returned for missing and foreign rows.
  perform 1 from walk_sharing.dogs where id = p_dog for update;
  if not exists (select 1 from walk_sharing.members where dog_id = p_dog and user_id = auth.uid()) then
    update walk_sharing.walks set ciphertext = null, elapsed_seconds = 0, distance_meters = 0,
                        started_at = null, ended_at = null, duplicate_of = null, deleted_at = now()
      where id = p_id and dog_id = p_dog and author = auth.uid() and deleted_at is null;
    return;
  end if;
  insert into walk_sharing.walks (id, dog_id, author, elapsed_seconds, distance_meters, deleted_at)
    values (p_id, p_dog, auth.uid(), 0, 0, now())
    on conflict (dog_id, id) do update set ciphertext = null, elapsed_seconds = 0, distance_meters = 0,
                                  started_at = null, ended_at = null, duplicate_of = null, deleted_at = now()
    where walks.dog_id = p_dog and walks.author = auth.uid() and walks.deleted_at is null;
  if not found and not exists (
    select 1 from walk_sharing.walks where id = p_id and dog_id = p_dog and author = auth.uid()
  ) then raise exception 'walk unavailable' using errcode = '42501'; end if;
end;
$$;

-- This batch preserves the existing per-dog cursors and visibility rules,
-- and caps both requests and response size even for long encrypted routes.
create function live_rpc.sharing_dog_feeds(p_requests jsonb) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  request jsonb;
  dog uuid;
  page jsonb;
  row_data jsonb;
  used_bytes integer := 2;
  response jsonb := '[]'::jsonb;
begin
  if jsonb_typeof(p_requests) is distinct from 'array' or jsonb_array_length(p_requests) not between 1 and 4 then
    raise exception 'invalid history batch' using errcode = '22023';
  end if;
  for request in select value from jsonb_array_elements(p_requests) loop
    dog := (request ->> 'dog')::uuid;
    perform walk_sharing.require_member(dog);
    if request ? 'after' then
      select coalesce(jsonb_agg(to_jsonb(activity) order by activity.revision), '[]'::jsonb) into page
      from live_rpc.sharing_walks(dog, (request ->> 'after')::bigint) as activity;
      page := jsonb_build_object('rows', page);
    else
      page := live_rpc.sharing_walks_history(dog, (request ->> 'before_time')::timestamptz, (request ->> 'before_id')::uuid);
    end if;
    row_data := jsonb_build_object('dog', dog, 'page', page);
    used_bytes := used_bytes + octet_length(row_data::text) + 1;
    exit when used_bytes > 10010000 and jsonb_array_length(response) > 0;
    response := response || jsonb_build_array(row_data);
  end loop;
  return response;
end;
$$;


alter table review_walk_sharing.dogs
  add column primary_profile boolean not null default true,
  add column name text check (char_length(btrim(name)) between 1 and 35),
  add column description text not null default '' check (char_length(description) <= 160),
  add column photo_jpeg text check (case when photo_jpeg is null then true
    when octet_length(photo_jpeg) > 1333336 then false
    else substring(decode(photo_jpeg, 'base64') for 3) = decode('ffd8ff', 'hex') end);
alter table review_walk_sharing.dogs drop constraint dogs_creator_key;
create unique index dog_creator_primary on review_walk_sharing.dogs(creator) where primary_profile;
create index dog_creator_profiles on review_walk_sharing.dogs(creator);

create or replace function review_rpc.sharing_groups() returns table (id uuid, personal boolean, key_hash text)
language sql stable security definer set search_path = '' as $$
  select d.id, coalesce(d.creator = auth.uid(), false), d.key_hash
  from review_walk_sharing.members m join review_walk_sharing.dogs d on d.id = m.dog_id
  where m.user_id = auth.uid()
  order by coalesce(d.creator = auth.uid(), false) desc, d.primary_profile desc, d.id;
$$;

create or replace function review_rpc.sharing_sync_state() returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'erased_at', review_rpc.sharing_activity_cutoff(),
    'admin', review_rpc.sharing_is_admin(),
    'groups', coalesce((
      select jsonb_agg(jsonb_build_object('id', d.id, 'personal', coalesce(d.creator = auth.uid(), false),
        'key_hash', d.key_hash, 'primary_profile', d.primary_profile, 'name', d.name,
        'revision', d.revision) order by (d.creator = auth.uid()) desc nulls last, d.primary_profile desc, d.id)
      from review_walk_sharing.members m join review_walk_sharing.dogs d on d.id = m.dog_id
      where m.user_id = auth.uid()
    ), '[]'::jsonb));
$$;

create function review_rpc.sharing_dog_add(p_id uuid, p_admin_key text, p_key_hash text,
    p_name text, p_description text, p_photo text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if not exists (select 1 from review_walk_sharing.profiles where id = auth.uid()) then
    raise exception 'profile required' using errcode = '42501';
  end if;
  insert into review_walk_sharing.dogs (id, creator, admin_key_envelope, key_hash, primary_profile, name, description, photo_jpeg)
    values (p_id, auth.uid(), p_admin_key, p_key_hash, false, btrim(p_name), btrim(p_description), p_photo)
    on conflict (id) do update set name = excluded.name, description = excluded.description,
      photo_jpeg = excluded.photo_jpeg
    where dogs.creator = auth.uid() and dogs.admin_key_envelope = p_admin_key
      and dogs.key_hash = p_key_hash and not dogs.primary_profile;
  if not exists (select 1 from review_walk_sharing.dogs
    where id = p_id and creator = auth.uid() and admin_key_envelope = p_admin_key
      and key_hash = p_key_hash and not primary_profile) then
    raise exception 'dog already exists' using errcode = '42501';
  end if;
  insert into review_walk_sharing.members (dog_id, user_id) values (p_id, auth.uid()) on conflict do nothing;
end;
$$;

create function review_rpc.sharing_dog_update(p_id uuid, p_name text, p_description text, p_photo text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  update review_walk_sharing.dogs set name = btrim(p_name), description = btrim(p_description), photo_jpeg = p_photo
    where id = p_id and creator = auth.uid();
  if not found then raise exception 'dog owner required' using errcode = '42501'; end if;
end;
$$;

create function review_rpc.sharing_dog_profile(p_id uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  perform review_walk_sharing.require_member(p_id);
  return (
    select jsonb_build_object('name', d.name, 'description', d.description,
      'photo', d.photo_jpeg, 'caregivers', case when d.creator = auth.uid() then coalesce((
        select jsonb_agg(jsonb_build_object('id', p.id, 'name', p.display_name) order by p.display_name, p.id)
        from review_walk_sharing.members m join review_walk_sharing.profiles p on p.id = m.user_id
        where m.dog_id = p_id and m.user_id <> auth.uid()
      ), '[]'::jsonb) else '[]'::jsonb end)
    from review_walk_sharing.dogs d where d.id = p_id
  );
end;
$$;

create function review_rpc.sharing_dog_remove_caregiver(p_id uuid, p_user uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform 1 from review_walk_sharing.dogs where id = p_id and creator = auth.uid() for update;
  if not found or p_user = auth.uid() then
    raise exception 'dog owner required' using errcode = '42501';
  end if;
  delete from review_walk_sharing.invites where dog_id = p_id;
  delete from review_walk_sharing.members where dog_id = p_id and user_id = p_user;
end;
$$;

create or replace function review_rpc.sharing_delete_walk(p_dog uuid, p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform 1 from review_walk_sharing.profiles where id = auth.uid() for key share;
  -- Former caregivers can still erase their own existing data. The same
  -- result is returned for missing and foreign rows.
  perform 1 from review_walk_sharing.dogs where id = p_dog for update;
  if not exists (select 1 from review_walk_sharing.members where dog_id = p_dog and user_id = auth.uid()) then
    update review_walk_sharing.walks set ciphertext = null, elapsed_seconds = 0, distance_meters = 0,
                        started_at = null, ended_at = null, duplicate_of = null, deleted_at = now()
      where id = p_id and dog_id = p_dog and author = auth.uid() and deleted_at is null;
    return;
  end if;
  insert into review_walk_sharing.walks (id, dog_id, author, elapsed_seconds, distance_meters, deleted_at)
    values (p_id, p_dog, auth.uid(), 0, 0, now())
    on conflict (dog_id, id) do update set ciphertext = null, elapsed_seconds = 0, distance_meters = 0,
                                  started_at = null, ended_at = null, duplicate_of = null, deleted_at = now()
    where walks.dog_id = p_dog and walks.author = auth.uid() and walks.deleted_at is null;
  if not found and not exists (
    select 1 from review_walk_sharing.walks where id = p_id and dog_id = p_dog and author = auth.uid()
  ) then raise exception 'walk unavailable' using errcode = '42501'; end if;
end;
$$;

-- This batch preserves the existing per-dog cursors and visibility rules,
-- and caps both requests and response size even for long encrypted routes.
create function review_rpc.sharing_dog_feeds(p_requests jsonb) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  request jsonb;
  dog uuid;
  page jsonb;
  row_data jsonb;
  used_bytes integer := 2;
  response jsonb := '[]'::jsonb;
begin
  if jsonb_typeof(p_requests) is distinct from 'array' or jsonb_array_length(p_requests) not between 1 and 4 then
    raise exception 'invalid history batch' using errcode = '22023';
  end if;
  for request in select value from jsonb_array_elements(p_requests) loop
    dog := (request ->> 'dog')::uuid;
    perform review_walk_sharing.require_member(dog);
    if request ? 'after' then
      select coalesce(jsonb_agg(to_jsonb(activity) order by activity.revision), '[]'::jsonb) into page
      from review_rpc.sharing_walks(dog, (request ->> 'after')::bigint) as activity;
      page := jsonb_build_object('rows', page);
    else
      page := review_rpc.sharing_walks_history(dog, (request ->> 'before_time')::timestamptz, (request ->> 'before_id')::uuid);
    end if;
    row_data := jsonb_build_object('dog', dog, 'page', page);
    used_bytes := used_bytes + octet_length(row_data::text) + 1;
    exit when used_bytes > 10010000 and jsonb_array_length(response) > 0;
    response := response || jsonb_build_array(row_data);
  end loop;
  return response;
end;
$$;


revoke all on function live_rpc.sharing_dog_add(uuid,text,text,text,text,text),
  review_rpc.sharing_dog_add(uuid,text,text,text,text,text) from public, anon, authenticated;
create function public.sharing_dog_add(p_id uuid,p_admin_key text,p_key_hash text,p_name text,p_description text,p_photo text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  case live_rpc.account_scope()
    when 'live' then perform live_rpc.sharing_dog_add(p_id,p_admin_key,p_key_hash,p_name,p_description,p_photo);
    when 'review' then perform review_rpc.sharing_dog_add(p_id,p_admin_key,p_key_hash,p_name,p_description,p_photo);
    else raise exception 'ShibaWalk account required' using errcode = '42501';
  end case;
end;
$$;
revoke all on function public.sharing_dog_add(uuid,text,text,text,text,text) from public, anon, authenticated;
grant execute on function public.sharing_dog_add(uuid,text,text,text,text,text) to authenticated;

revoke all on function live_rpc.sharing_dog_update(uuid,text,text,text),
  review_rpc.sharing_dog_update(uuid,text,text,text) from public, anon, authenticated;
create function public.sharing_dog_update(p_id uuid,p_name text,p_description text,p_photo text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  case live_rpc.account_scope()
    when 'live' then perform live_rpc.sharing_dog_update(p_id,p_name,p_description,p_photo);
    when 'review' then perform review_rpc.sharing_dog_update(p_id,p_name,p_description,p_photo);
    else raise exception 'ShibaWalk account required' using errcode = '42501';
  end case;
end;
$$;
revoke all on function public.sharing_dog_update(uuid,text,text,text) from public, anon, authenticated;
grant execute on function public.sharing_dog_update(uuid,text,text,text) to authenticated;

revoke all on function live_rpc.sharing_dog_profile(uuid),
  review_rpc.sharing_dog_profile(uuid) from public, anon, authenticated;
create function public.sharing_dog_profile(p_id uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  case live_rpc.account_scope()
    when 'live' then return live_rpc.sharing_dog_profile(p_id);
    when 'review' then return review_rpc.sharing_dog_profile(p_id);
    else raise exception 'ShibaWalk account required' using errcode = '42501';
  end case;
end;
$$;
revoke all on function public.sharing_dog_profile(uuid) from public, anon, authenticated;
grant execute on function public.sharing_dog_profile(uuid) to authenticated;

revoke all on function live_rpc.sharing_dog_remove_caregiver(uuid,uuid),
  review_rpc.sharing_dog_remove_caregiver(uuid,uuid) from public, anon, authenticated;
create function public.sharing_dog_remove_caregiver(p_id uuid,p_user uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  case live_rpc.account_scope()
    when 'live' then perform live_rpc.sharing_dog_remove_caregiver(p_id,p_user);
    when 'review' then perform review_rpc.sharing_dog_remove_caregiver(p_id,p_user);
    else raise exception 'ShibaWalk account required' using errcode = '42501';
  end case;
end;
$$;
revoke all on function public.sharing_dog_remove_caregiver(uuid,uuid) from public, anon, authenticated;
grant execute on function public.sharing_dog_remove_caregiver(uuid,uuid) to authenticated;

revoke all on function live_rpc.sharing_dog_feeds(jsonb),
  review_rpc.sharing_dog_feeds(jsonb) from public, anon, authenticated;
create function public.sharing_dog_feeds(p_requests jsonb) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  case live_rpc.account_scope()
    when 'live' then return live_rpc.sharing_dog_feeds(p_requests);
    when 'review' then return review_rpc.sharing_dog_feeds(p_requests);
    else raise exception 'ShibaWalk account required' using errcode = '42501';
  end case;
end;
$$;
revoke all on function public.sharing_dog_feeds(jsonb) from public, anon, authenticated;
grant execute on function public.sharing_dog_feeds(jsonb) to authenticated;
notify pgrst, 'reload schema';
commit;
