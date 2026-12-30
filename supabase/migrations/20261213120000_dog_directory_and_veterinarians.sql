begin;

alter table walk_sharing.dogs add column archived boolean not null default false;

create function live_rpc.sharing_dog_archive(p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare
  was_primary boolean;
  replacement uuid;
begin
  perform 1 from walk_sharing.profiles where id = auth.uid() for update;
  select primary_profile into was_primary
    from walk_sharing.dogs where id = p_id and creator = auth.uid() for update;
  if not found then raise exception 'dog owner required' using errcode = '42501'; end if;
  if exists (select 1 from walk_sharing.dogs where id = p_id and archived) then return; end if;
  select id into replacement from walk_sharing.dogs
    where creator = auth.uid() and id <> p_id and not archived order by id limit 1 for update;
  if replacement is null then raise exception 'keep one owned profile' using errcode = '22023'; end if;
  update walk_sharing.dogs set archived = true, primary_profile = false where id = p_id;
  if was_primary then update walk_sharing.dogs set primary_profile = true where id = replacement; end if;
  delete from walk_sharing.invites where dog_id = p_id;
end;
$$;
revoke all on function live_rpc.sharing_dog_archive(uuid) from public, anon, authenticated;

create function live_rpc.sharing_dog_avatars(p_ids uuid[]) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  if p_ids is null or cardinality(p_ids) > 5 then
    raise exception 'at most five dog profiles' using errcode = '22023';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', d.id, 'photo', d.photo_jpeg) order by d.id)
    from walk_sharing.dogs d
    join walk_sharing.members m on m.dog_id = d.id and m.user_id = auth.uid()
    where d.id = any(p_ids)
  ), '[]'::jsonb);
end;
$$;
revoke all on function live_rpc.sharing_dog_avatars(uuid[]) from public, anon, authenticated;

create or replace function live_rpc.sharing_sync_state() returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'erased_at', live_rpc.sharing_activity_cutoff(),
    'admin', live_rpc.sharing_is_admin(),
    'groups', coalesce((
      select jsonb_agg(jsonb_build_object('id', d.id, 'personal', coalesce(d.creator = auth.uid(), false),
        'key_hash', d.key_hash, 'primary_profile', d.primary_profile, 'name', d.name,
        'revision', d.revision, 'archived', d.archived) order by (d.creator = auth.uid()) desc nulls last, d.primary_profile desc, d.id)
      from walk_sharing.members m join walk_sharing.dogs d on d.id = m.dog_id
      where m.user_id = auth.uid()
    ), '[]'::jsonb));
$$;

create table walk_discovery.veterinarians (
  id text primary key check (id ~ '^[a-z0-9][a-z0-9-]{1,63}$'),
  name text not null,
  locality text not null,
  address text not null,
  phone text not null check (phone ~ '^\+48[0-9]{9}$'),
  website text not null check (website like 'https://%'),
  latitude double precision not null check (latitude between -90 and 90),
  longitude double precision not null check (longitude between -180 and 180)
);
alter table walk_discovery.veterinarians enable row level security;
revoke all on walk_discovery.veterinarians from public, anon, authenticated;

insert into walk_discovery.veterinarians (id, name, locality, address, phone, website, latitude, longitude) values
  ('arka-krakow', 'Klinika Weterynaryjna Arka', 'Kraków', 'ul. Chłopska 2A', '+48126588365', 'https://arka-vet.pl/kontakt/', 50.0253, 19.984),
  ('luxvet24-krakow', 'Lecznica Weterynaryjna LuxVet24', 'Kraków', 'ul. Młodej Polski 12', '+48122041700', 'https://luxvet24.pl/kontakt/', 50.073626, 19.901235),
  ('krakvet-beskidzka', 'Krak-Vet – Beskidzka', 'Kraków', 'ul. Beskidzka 15', '+48126555533', 'https://www.krakvet.eu/kontakt/', 50.0181, 19.9511),
  ('krakvet-zlotego-wieku', 'Krak-Vet – Złotego Wieku', 'Kraków', 'os. Złotego Wieku 88', '+48126477677', 'https://www.krakvet.eu/kontakt/', 50.095608, 19.997468),
  ('royal-vet-krakow', 'Klinika Weterynaryjna Royal-Vet', 'Kraków', 'os. Centrum E 15', '+48123131313', 'https://weterynarzkrakow.com.pl/kontakt.html', 50.0704, 20.0387),
  ('vet4u-wieliczka', 'Gabinet Weterynaryjny Vet4U', 'Wieliczka', 'ul. Nowy Świat 27', '+48123072002', 'https://www.vet4u.pl/kontakt/', 49.9852, 20.0454),
  ('aba-vet-wieliczka', 'Przychodnia Weterynaryjna ABA-VET', 'Wieliczka', 'ul. Warzycka 37', '+48122785732', 'https://www.lekmedwet.pl/kontakt', 49.99, 20.0756),
  ('zdrowy-zwierzak-wieliczka', 'Centrum Weterynaryjne Zdrowy Zwierzak', 'Wieliczka', 'ul. Modrzewiowa 2B', '+48533343828', 'https://przychodnia-zwierzak.pl/', 49.9965977, 20.0186233);
create or replace function walk_discovery.community_target(p_target text, p_lock boolean)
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
  elsif p_target ~ '^vet:[a-z0-9][a-z0-9-]{1,63}$' then
    if p_lock then perform 1 from walk_discovery.veterinarians where id = substr(p_target, 5) for update; end if;
    return query select null::uuid, 0, 0 from walk_discovery.veterinarians v where v.id = substr(p_target, 5);
  elsif p_target ~ '^walk:[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$' then
    if p_lock then perform 1 from walk_discovery.routes where id = substr(p_target, 6)::uuid for update; end if;
    return query select r.id, case when cardinality(r.photo_jpegs) = 0 then 2 else cardinality(r.photo_jpegs) end,
      cardinality(r.photo_jpegs) from walk_discovery.routes r
      where r.id = substr(p_target, 6)::uuid and r.status = 'published';
  end if;
  if not found then raise exception 'place unavailable' using errcode = '42501'; end if;
end;
$$;

alter table review_walk_sharing.dogs add column archived boolean not null default false;

create function review_rpc.sharing_dog_archive(p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare
  was_primary boolean;
  replacement uuid;
begin
  perform 1 from review_walk_sharing.profiles where id = auth.uid() for update;
  select primary_profile into was_primary
    from review_walk_sharing.dogs where id = p_id and creator = auth.uid() for update;
  if not found then raise exception 'dog owner required' using errcode = '42501'; end if;
  if exists (select 1 from review_walk_sharing.dogs where id = p_id and archived) then return; end if;
  select id into replacement from review_walk_sharing.dogs
    where creator = auth.uid() and id <> p_id and not archived order by id limit 1 for update;
  if replacement is null then raise exception 'keep one owned profile' using errcode = '22023'; end if;
  update review_walk_sharing.dogs set archived = true, primary_profile = false where id = p_id;
  if was_primary then update review_walk_sharing.dogs set primary_profile = true where id = replacement; end if;
  delete from review_walk_sharing.invites where dog_id = p_id;
end;
$$;
revoke all on function review_rpc.sharing_dog_archive(uuid) from public, anon, authenticated;

create function review_rpc.sharing_dog_avatars(p_ids uuid[]) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  if p_ids is null or cardinality(p_ids) > 5 then
    raise exception 'at most five dog profiles' using errcode = '22023';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', d.id, 'photo', d.photo_jpeg) order by d.id)
    from review_walk_sharing.dogs d
    join review_walk_sharing.members m on m.dog_id = d.id and m.user_id = auth.uid()
    where d.id = any(p_ids)
  ), '[]'::jsonb);
end;
$$;
revoke all on function review_rpc.sharing_dog_avatars(uuid[]) from public, anon, authenticated;

create or replace function review_rpc.sharing_sync_state() returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'erased_at', review_rpc.sharing_activity_cutoff(),
    'admin', review_rpc.sharing_is_admin(),
    'groups', coalesce((
      select jsonb_agg(jsonb_build_object('id', d.id, 'personal', coalesce(d.creator = auth.uid(), false),
        'key_hash', d.key_hash, 'primary_profile', d.primary_profile, 'name', d.name,
        'revision', d.revision, 'archived', d.archived) order by (d.creator = auth.uid()) desc nulls last, d.primary_profile desc, d.id)
      from review_walk_sharing.members m join review_walk_sharing.dogs d on d.id = m.dog_id
      where m.user_id = auth.uid()
    ), '[]'::jsonb));
$$;

create table review_walk_discovery.veterinarians (
  id text primary key check (id ~ '^[a-z0-9][a-z0-9-]{1,63}$'),
  name text not null,
  locality text not null,
  address text not null,
  phone text not null check (phone ~ '^\+48[0-9]{9}$'),
  website text not null check (website like 'https://%'),
  latitude double precision not null check (latitude between -90 and 90),
  longitude double precision not null check (longitude between -180 and 180)
);
alter table review_walk_discovery.veterinarians enable row level security;
revoke all on review_walk_discovery.veterinarians from public, anon, authenticated;

insert into review_walk_discovery.veterinarians select * from walk_discovery.veterinarians;
create or replace function review_walk_discovery.community_target(p_target text, p_lock boolean)
returns table(route_id uuid, photo_limit integer, original_count integer)
language plpgsql security definer set search_path = '' as $$
begin
  if not exists (select 1 from review_walk_sharing.profiles where id = auth.uid() and account_terms_at is not null) then
    raise exception 'accepted app terms required' using errcode = '42501';
  end if;
  if p_target ~ '^park:(node|way|relation)/[0-9]+$' then
    if p_lock then perform 1 from review_walk_discovery.parks where id = substr(p_target, 6) for update; end if;
    return query select null::uuid, 5, p.original_photos::integer
      from review_walk_discovery.parks p where p.id = substr(p_target, 6);
  elsif p_target ~ '^vet:[a-z0-9][a-z0-9-]{1,63}$' then
    if p_lock then perform 1 from review_walk_discovery.veterinarians where id = substr(p_target, 5) for update; end if;
    return query select null::uuid, 0, 0 from review_walk_discovery.veterinarians v where v.id = substr(p_target, 5);
  elsif p_target ~ '^walk:[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$' then
    if p_lock then perform 1 from review_walk_discovery.routes where id = substr(p_target, 6)::uuid for update; end if;
    return query select r.id, case when cardinality(r.photo_jpegs) = 0 then 2 else cardinality(r.photo_jpegs) end,
      cardinality(r.photo_jpegs) from review_walk_discovery.routes r
      where r.id = substr(p_target, 6)::uuid and r.status = 'published';
  end if;
  if not found then raise exception 'place unavailable' using errcode = '42501'; end if;
end;
$$;

create function public.sharing_dog_archive(p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  case live_rpc.account_scope()
    when 'live' then perform live_rpc.sharing_dog_archive(p_id);
    when 'review' then perform review_rpc.sharing_dog_archive(p_id);
    else raise exception 'ShibaWalk account required' using errcode = '42501';
  end case;
end;
$$;
revoke all on function public.sharing_dog_archive(uuid) from public, anon, authenticated;
grant execute on function public.sharing_dog_archive(uuid) to authenticated;

create function public.sharing_dog_avatars(p_ids uuid[]) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  case live_rpc.account_scope()
    when 'live' then return live_rpc.sharing_dog_avatars(p_ids);
    when 'review' then return review_rpc.sharing_dog_avatars(p_ids);
    else raise exception 'ShibaWalk account required' using errcode = '42501';
  end case;
end;
$$;
revoke all on function public.sharing_dog_avatars(uuid[]) from public, anon, authenticated;
grant execute on function public.sharing_dog_avatars(uuid[]) to authenticated;

commit;
