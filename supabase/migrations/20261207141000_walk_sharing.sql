begin;

create schema walk_sharing;
revoke all on schema walk_sharing from public, anon, authenticated;

create table walk_sharing.profiles (
  id uuid primary key references auth.users on delete cascade,
  display_name text not null check (char_length(btrim(display_name)) between 1 and 60),
  consent_version integer not null check (consent_version = 1),
  consent_at timestamptz not null default now()
);

create table walk_sharing.dogs (
  id uuid primary key,
  creator uuid unique references walk_sharing.profiles on delete set null,
  revision bigint not null default 0,
  key_hash text not null check (key_hash ~ '^[0-9a-f]{64}$'),
  admin_key_envelope text not null check (char_length(admin_key_envelope) = 124)
);

create table walk_sharing.members (
  dog_id uuid not null references walk_sharing.dogs on delete cascade,
  user_id uuid not null references walk_sharing.profiles on delete cascade,
  primary key (dog_id, user_id)
);
create index members_by_user on walk_sharing.members (user_id, dog_id);

create table walk_sharing.invites (
  token_hash text primary key check (token_hash ~ '^[0-9a-f]{64}$'),
  dog_id uuid not null references walk_sharing.dogs on delete cascade,
  issuer uuid not null references walk_sharing.profiles on delete cascade,
  expires_at timestamptz not null default now() + interval '15 minutes'
);

create table walk_sharing.walks (
  id uuid primary key,
  dog_id uuid not null references walk_sharing.dogs on delete cascade,
  author uuid references walk_sharing.profiles on delete set null,
  ciphertext text,
  elapsed_seconds integer not null check (elapsed_seconds between 0 and 31557600),
  distance_meters integer not null check (distance_meters between 0 and 100000000),
  uploaded_at timestamptz not null default now(),
  revision bigint not null,
  deleted_at timestamptz,
  check ((deleted_at is null and author is not null and ciphertext is not null and char_length(ciphertext) between 40 and 8388608)
      or (deleted_at is not null and ciphertext is null and elapsed_seconds = 0 and distance_meters = 0))
);
create index walks_by_revision on walk_sharing.walks (dog_id, revision);
create index walks_by_author on walk_sharing.walks (author);
create index live_walks_by_date on walk_sharing.walks (uploaded_at desc, id) where deleted_at is null;

create table walk_sharing.administrators (
  user_id uuid primary key references auth.users on delete cascade,
  singleton boolean not null default true unique check (singleton)
);

create table walk_sharing.admin_route_access (
  id bigint generated always as identity primary key,
  administrator uuid,
  walk_id uuid not null,
  viewed_at timestamptz not null default now()
);

alter table walk_sharing.admin_route_access enable row level security;
alter table walk_sharing.profiles enable row level security;
alter table walk_sharing.dogs enable row level security;
alter table walk_sharing.members enable row level security;
alter table walk_sharing.invites enable row level security;
alter table walk_sharing.walks enable row level security;
alter table walk_sharing.administrators enable row level security;

-- Changes for a dog use its row lock so a later revision cannot commit first.
create function walk_sharing.assign_revision() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if tg_op = 'UPDATE' and old.author is not null and new.author is null and new.deleted_at is not null then
    -- The preceding erasure already published a tombstone. The FK only clears its author.
    return new;
  end if;
  update walk_sharing.dogs set revision = revision + 1 where id = new.dog_id
    returning revision into new.revision;
  return new;
end;
$$;

create trigger walk_revision before insert or update on walk_sharing.walks
  for each row execute function walk_sharing.assign_revision();

create function walk_sharing.require_member(p_dog uuid) returns void
language plpgsql stable set search_path = '' as $$
begin
  if not exists (
    select 1 from walk_sharing.members where dog_id = p_dog and user_id = auth.uid()
  ) then raise exception 'not a member' using errcode = '42501'; end if;
end;
$$;

create function walk_sharing.require_admin() returns void
language plpgsql stable set search_path = '' as $$
begin
  if not exists (select 1 from walk_sharing.administrators where user_id = auth.uid()) then
    raise exception 'administrator required' using errcode = '42501';
  end if;
end;
$$;

create function public.sharing_profile(p_name text, p_consent_version integer) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is null or p_consent_version is distinct from 1 then
    raise exception 'current consent required' using errcode = '42501';
  end if;
  if exists (select 1 from walk_sharing.profiles where id = auth.uid() and display_name <> btrim(p_name)) then
    update walk_sharing.walks set ciphertext = ciphertext where author = auth.uid() and deleted_at is null;
  end if;
  insert into walk_sharing.profiles (id, display_name, consent_version)
    values (auth.uid(), btrim(p_name), p_consent_version)
    on conflict (id) do update set display_name = excluded.display_name;
end;
$$;

create function public.sharing_groups() returns table (id uuid, personal boolean, key_hash text)
language sql stable security definer set search_path = '' as $$
  select d.id, coalesce(d.creator = auth.uid(), false), d.key_hash
  from walk_sharing.members m join walk_sharing.dogs d on d.id = m.dog_id
  where m.user_id = auth.uid()
  order by coalesce(d.creator = auth.uid(), false) desc, d.id;
$$;

create function public.sharing_create_dog(p_id uuid, p_admin_key text, p_key_hash text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if not exists (select 1 from walk_sharing.profiles where id = auth.uid()) then
    raise exception 'profile required' using errcode = '42501';
  end if;
  insert into walk_sharing.dogs (id, creator, admin_key_envelope, key_hash) values (p_id, auth.uid(), p_admin_key, p_key_hash)
    on conflict (id) do nothing;
  if not exists (select 1 from walk_sharing.dogs where id = p_id and creator = auth.uid()
                 and admin_key_envelope = p_admin_key and key_hash = p_key_hash) then
    raise exception 'dog already exists' using errcode = '42501';
  end if;
  insert into walk_sharing.members (dog_id, user_id) values (p_id, auth.uid()) on conflict do nothing;
end;
$$;

create function public.sharing_invite(p_dog uuid, p_token_hash text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform walk_sharing.require_member(p_dog);
  -- Creating a new code replaces the issuer's previous code for this dog.
  perform 1 from walk_sharing.members where dog_id = p_dog and user_id = auth.uid() for update;
  delete from walk_sharing.invites where expires_at <= now() or (dog_id = p_dog and issuer = auth.uid());
  insert into walk_sharing.invites (dog_id, token_hash, issuer) values (p_dog, p_token_hash, auth.uid());
end;
$$;

create function public.sharing_join(p_dog uuid, p_token text) returns void
language plpgsql security definer set search_path = '' as $$
declare inviter uuid;
begin
  if not exists (select 1 from walk_sharing.profiles where id = auth.uid())
      or p_token is null or char_length(p_token) <> 44 then
    raise exception 'invalid invite' using errcode = '42501';
  end if;
  delete from walk_sharing.invites i
    where i.token_hash = encode(sha256(convert_to(p_token, 'UTF8')), 'hex')
      and i.dog_id = p_dog and i.expires_at > now() and i.issuer <> auth.uid()
      and exists (select 1 from walk_sharing.members m where m.dog_id = p_dog and m.user_id = i.issuer)
    returning i.issuer into inviter;
  if inviter is null then raise exception 'invalid invite' using errcode = '42501'; end if;
  insert into walk_sharing.members (dog_id, user_id) values (p_dog, auth.uid()) on conflict do nothing;
end;
$$;

create function public.sharing_put_walk(p_dog uuid, p_id uuid, p_ciphertext text,
  p_elapsed integer, p_distance integer) returns boolean
language plpgsql security definer set search_path = '' as $$
declare same_walk boolean;
begin
  perform walk_sharing.require_member(p_dog);
  if p_ciphertext is null then raise exception 'missing ciphertext' using errcode = '22023'; end if;
  insert into walk_sharing.walks (id, dog_id, author, ciphertext, elapsed_seconds, distance_meters)
    values (p_id, p_dog, auth.uid(), p_ciphertext, p_elapsed, p_distance)
    on conflict (id) do nothing;
  select deleted_at is null into same_walk from walk_sharing.walks
    where id = p_id and dog_id = p_dog and author = auth.uid();
  if not found then raise exception 'walk unavailable' using errcode = '42501'; end if;
  return same_walk;
end;
$$;

create function public.sharing_delete_walk(p_dog uuid, p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform walk_sharing.require_member(p_dog);
  -- Deleting before a delayed upload makes a tombstone too.
  insert into walk_sharing.walks (id, dog_id, author, elapsed_seconds, distance_meters, deleted_at)
    values (p_id, p_dog, auth.uid(), 0, 0, now())
    on conflict (id) do update set ciphertext = null, elapsed_seconds = 0, distance_meters = 0,
                                  deleted_at = coalesce(walks.deleted_at, now())
    where walks.dog_id = p_dog and walks.author = auth.uid() and walks.deleted_at is null;
  if not found and not exists (
    select 1 from walk_sharing.walks where id = p_id and dog_id = p_dog and author = auth.uid()
  ) then raise exception 'walk unavailable' using errcode = '42501'; end if;
end;
$$;

create function public.sharing_walks(p_dog uuid, p_after bigint)
returns table (id uuid, dog_id uuid, author uuid, display_name text, ciphertext text, revision bigint, deleted boolean)
language plpgsql stable security definer set search_path = '' as $$
begin
  perform walk_sharing.require_member(p_dog);
  return query
    select w.id, w.dog_id, w.author, coalesce(p.display_name, ''), w.ciphertext, w.revision, w.deleted_at is not null
    from walk_sharing.walks w left join walk_sharing.profiles p on p.id = w.author
    where w.dog_id = p_dog and w.revision > p_after
    order by w.revision limit 10;
end;
$$;

create function public.sharing_is_admin() returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from walk_sharing.administrators where user_id = auth.uid());
$$;

create function public.sharing_admin_stats() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  perform walk_sharing.require_admin();
  return (
    select jsonb_build_object(
      'groups', (select count(distinct dog_id) from walk_sharing.members),
      'active_groups', count(distinct dog_id) filter (where uploaded_at >= now() - interval '7 days'),
      'shared_groups', (select count(*) from (
        select dog_id from walk_sharing.walks where deleted_at is null group by dog_id having count(distinct author) > 1
      ) shared),
      'walks', count(*),
      'recent_walks', count(*) filter (where uploaded_at >= now() - interval '7 days'),
      'distance', coalesce(sum(distance_meters), 0),
      'average_elapsed', coalesce(avg(elapsed_seconds), 0)
    ) from walk_sharing.walks where deleted_at is null
  );
end;
$$;

create function public.sharing_admin_recent(p_before timestamptz, p_id uuid) returns table (
  id uuid, uploaded_at timestamptz, distance_meters integer, elapsed_seconds integer
)
language plpgsql stable security definer set search_path = '' as $$
begin
  perform walk_sharing.require_admin();
  return query select w.id, w.uploaded_at, w.distance_meters, w.elapsed_seconds
    from walk_sharing.walks w where w.deleted_at is null
      and (p_before is null or (w.uploaded_at, w.id) < (p_before, p_id))
    order by w.uploaded_at desc, w.id desc limit 50;
end;
$$;

create function public.sharing_admin_route(p_id uuid) returns table (
  id uuid, dog_id uuid, author uuid, display_name text, ciphertext text, admin_key_envelope text
)
language plpgsql security definer set search_path = '' as $$
begin
  perform walk_sharing.require_admin();
  insert into walk_sharing.admin_route_access (administrator, walk_id)
    select auth.uid(), w.id from walk_sharing.walks w where w.id = p_id and w.deleted_at is null;
  return query select w.id, w.dog_id, w.author, p.display_name, w.ciphertext, d.admin_key_envelope
    from walk_sharing.walks w
    join walk_sharing.dogs d on d.id = w.dog_id
    join walk_sharing.profiles p on p.id = w.author
    where w.id = p_id and w.deleted_at is null;
end;
$$;

create function walk_sharing.erase_account_walks() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  update walk_sharing.walks set ciphertext = null, elapsed_seconds = 0, distance_meters = 0,
    deleted_at = coalesce(deleted_at, now())
    where author = old.id;
  return old;
end;
$$;

create trigger erase_account_walks before delete on walk_sharing.profiles
  for each row execute function walk_sharing.erase_account_walks();

revoke all on all tables in schema walk_sharing from public, anon, authenticated;
revoke all on all functions in schema walk_sharing from public, anon, authenticated;

revoke all on function
  public.sharing_profile(text, integer), public.sharing_groups(),
  public.sharing_create_dog(uuid, text, text), public.sharing_invite(uuid, text), public.sharing_join(uuid, text),
  public.sharing_put_walk(uuid, uuid, text, integer, integer), public.sharing_delete_walk(uuid, uuid),
  public.sharing_walks(uuid, bigint), public.sharing_is_admin(), public.sharing_admin_stats(),
  public.sharing_admin_recent(timestamptz, uuid), public.sharing_admin_route(uuid)
  from public, anon, authenticated;

grant execute on function
  public.sharing_profile(text, integer), public.sharing_groups(),
  public.sharing_create_dog(uuid, text, text), public.sharing_invite(uuid, text), public.sharing_join(uuid, text),
  public.sharing_put_walk(uuid, uuid, text, integer, integer), public.sharing_delete_walk(uuid, uuid),
  public.sharing_walks(uuid, bigint), public.sharing_is_admin(), public.sharing_admin_stats(),
  public.sharing_admin_recent(timestamptz, uuid), public.sharing_admin_route(uuid)
  to authenticated;

commit;
