begin;

alter table walk_sharing.walks drop constraint walks_pkey;
alter table walk_sharing.walks add primary key (dog_id, id);
alter table walk_sharing.admin_route_access add column dog_id uuid;

alter table walk_sharing.walks
  add column started_at timestamptz,
  add column ended_at timestamptz,
  add column duplicate_of uuid,
  add constraint duplicate_within_dog foreign key (dog_id, duplicate_of) references walk_sharing.walks (dog_id, id),
  add constraint walk_period_valid check (
    (started_at is null and ended_at is null)
    or (started_at is not null and ended_at is not null
        and isfinite(started_at) and isfinite(ended_at) and ended_at > started_at
        and ended_at - started_at <= interval '366 days')
  ),
  add constraint walk_not_own_duplicate check (duplicate_of is null or duplicate_of <> id);
create index walks_by_outing on walk_sharing.walks (dog_id, duplicate_of, author) where deleted_at is null;
create index walks_outings_by_start on walk_sharing.walks (dog_id, started_at)
  where deleted_at is null and duplicate_of is null;

create or replace function public.sharing_profile(p_name text, p_consent_version integer) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is null or p_consent_version is distinct from 1 then
    raise exception 'current consent required' using errcode = '42501';
  end if;
  perform 1 from walk_sharing.profiles where id = auth.uid() for no key update;
  if exists (select 1 from walk_sharing.profiles where id = auth.uid() and display_name <> btrim(p_name)) then
    perform 1 from walk_sharing.dogs where id in (
      select dog_id from walk_sharing.walks where author = auth.uid() and deleted_at is null
    ) order by id for update;
    update walk_sharing.walks set ciphertext = ciphertext where author = auth.uid() and deleted_at is null;
  end if;
  insert into walk_sharing.profiles (id, display_name, consent_version)
    values (auth.uid(), btrim(p_name), p_consent_version)
    on conflict (id) do update set display_name = excluded.display_name;
end;
$$;

drop function public.sharing_put_walk(uuid, uuid, text, integer, integer);
create function public.sharing_put_walk(p_dog uuid, p_id uuid, p_ciphertext text,
  p_elapsed integer, p_distance integer, p_started timestamptz default null, p_ended timestamptz default null)
returns boolean language plpgsql security definer set search_path = '' as $$
declare
  previous walk_sharing.walks%rowtype;
  first_walk uuid;
begin
  perform 1 from walk_sharing.profiles where id = auth.uid() for key share;
  perform walk_sharing.require_member(p_dog);
  perform 1 from walk_sharing.dogs where id = p_dog for update;
  select * into previous from walk_sharing.walks where dog_id = p_dog and id = p_id;
  if found then
    if previous.author is distinct from auth.uid() then
      raise exception 'walk unavailable' using errcode = '42501';
    end if;
    return previous.deleted_at is null;
  end if;
  if p_ciphertext is null then raise exception 'missing ciphertext' using errcode = '22023'; end if;

  if p_started < p_ended and p_distance > 0 then
    select w.id into first_walk
    from walk_sharing.walks w
    where w.dog_id = p_dog and w.deleted_at is null and w.duplicate_of is null
      and w.author <> auth.uid() and w.started_at < p_ended and w.ended_at > p_started
      and least(w.distance_meters, p_distance) * 4::bigint >= greatest(w.distance_meters, p_distance) * 3::bigint
      and least(w.ended_at, p_ended) - greatest(w.started_at, p_started)
        >= greatest(w.ended_at - w.started_at, p_ended - p_started) * 0.75
      and not exists (
        select 1 from walk_sharing.walks mine
        where mine.dog_id = w.dog_id and mine.duplicate_of = w.id and mine.author = auth.uid() and mine.deleted_at is null
      )
    order by w.uploaded_at, w.id limit 1;
  end if;

  insert into walk_sharing.walks
    (id, dog_id, author, ciphertext, elapsed_seconds, distance_meters, started_at, ended_at, duplicate_of)
    values (p_id, p_dog, auth.uid(), p_ciphertext, p_elapsed, p_distance, p_started, p_ended, first_walk);
  if first_walk is not null then
    -- Publish the original again so the second author loses the now-hidden copy.
    update walk_sharing.walks set duplicate_of = null where dog_id = p_dog and id = first_walk;
  end if;
  return true;
end;
$$;

create or replace function public.sharing_delete_walk(p_dog uuid, p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform 1 from walk_sharing.profiles where id = auth.uid() for key share;
  perform walk_sharing.require_member(p_dog);
  perform 1 from walk_sharing.dogs where id = p_dog for update;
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

create function walk_sharing.reconcile_deleted_outing() returns trigger
language plpgsql security definer set search_path = '' as $$
declare successor uuid;
begin
  if old.duplicate_of is not null then
    -- The author of the deleted duplicate should see the original again.
    update walk_sharing.walks set duplicate_of = null where dog_id = old.dog_id and id = old.duplicate_of and deleted_at is null;
  else
    select id into successor from walk_sharing.walks
      where dog_id = old.dog_id and duplicate_of = old.id and deleted_at is null order by uploaded_at, id limit 1;
    if successor is not null then
      update walk_sharing.walks set duplicate_of = null where dog_id = old.dog_id and id = successor;
      update walk_sharing.walks set duplicate_of = successor where dog_id = old.dog_id and duplicate_of = old.id and deleted_at is null;
    end if;
  end if;
  return new;
end;
$$;
revoke all on function walk_sharing.reconcile_deleted_outing() from public, anon, authenticated;
create trigger reconcile_deleted_outing after update of deleted_at on walk_sharing.walks
  for each row when (old.deleted_at is null and new.deleted_at is not null)
  execute function walk_sharing.reconcile_deleted_outing();

create or replace function walk_sharing.erase_account_walks() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  perform 1 from walk_sharing.dogs where id in (
    select dog_id from walk_sharing.walks where author = old.id
  ) order by id for update;
  update walk_sharing.walks set ciphertext = null, elapsed_seconds = 0, distance_meters = 0,
    started_at = null, ended_at = null, duplicate_of = null, deleted_at = coalesce(deleted_at, now())
    where author = old.id;
  return old;
end;
$$;

drop function public.sharing_walks(uuid, bigint);
create function public.sharing_walks(p_dog uuid, p_after bigint)
returns table (id uuid, dog_id uuid, author uuid, display_name text, ciphertext text, revision bigint,
               deleted boolean, hidden boolean, duplicate boolean)
language plpgsql stable security definer set search_path = '' as $$
begin
  perform walk_sharing.require_member(p_dog);
  return query
    with candidates as (
      select w.* from walk_sharing.walks w where w.dog_id = p_dog and w.revision > p_after
      order by w.revision limit 10
    ), visibility as (
      select c.*,
        c.deleted_at is null and (c.author = auth.uid() or (c.duplicate_of is null and not exists (
          select 1 from walk_sharing.walks mine
          where mine.dog_id = c.dog_id and mine.duplicate_of = c.id and mine.author = auth.uid() and mine.deleted_at is null
        ))) as visible
      from candidates c
    )
    select v.id, v.dog_id,
           case when v.visible then v.author end,
           case when v.visible then p.display_name else '' end,
           case when v.visible then v.ciphertext end,
           v.revision, v.deleted_at is not null, v.deleted_at is null and not v.visible,
           v.visible and v.duplicate_of is not null
    from visibility v left join walk_sharing.profiles p on p.id = v.author order by v.revision;
end;
$$;

create or replace function public.sharing_admin_stats() returns jsonb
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
    ) from walk_sharing.walks where deleted_at is null and duplicate_of is null
  );
end;
$$;

drop function public.sharing_admin_recent(timestamptz, uuid);
create function public.sharing_admin_recent(p_before timestamptz, p_id uuid, p_dog uuid)
returns table (id uuid, dog_id uuid, uploaded_at timestamptz, distance_meters integer, elapsed_seconds integer)
language plpgsql stable security definer set search_path = '' as $$
begin
  perform walk_sharing.require_admin();
  return query select w.id, w.dog_id, w.uploaded_at, w.distance_meters, w.elapsed_seconds
    from walk_sharing.walks w where w.deleted_at is null
      and (p_before is null or (w.uploaded_at, w.dog_id, w.id) < (p_before, p_dog, p_id))
    order by w.uploaded_at desc, w.dog_id desc, w.id desc limit 50;
end;
$$;

drop function public.sharing_admin_route(uuid);
create function public.sharing_admin_route(p_id uuid, p_dog uuid)
returns table (id uuid, dog_id uuid, author uuid, display_name text, ciphertext text, admin_key_envelope text)
language plpgsql security definer set search_path = '' as $$
begin
  perform walk_sharing.require_admin();
  insert into walk_sharing.admin_route_access (administrator, walk_id, dog_id)
    select auth.uid(), w.id, w.dog_id from walk_sharing.walks w
    where w.dog_id = p_dog and w.id = p_id and w.deleted_at is null;
  return query select w.id, w.dog_id, w.author, p.display_name, w.ciphertext, d.admin_key_envelope
    from walk_sharing.walks w
    join walk_sharing.dogs d on d.id = w.dog_id
    join walk_sharing.profiles p on p.id = w.author
    where w.dog_id = p_dog and w.id = p_id and w.deleted_at is null;
end;
$$;

revoke all on function public.sharing_put_walk(uuid, uuid, text, integer, integer, timestamptz, timestamptz),
  public.sharing_walks(uuid, bigint), public.sharing_admin_recent(timestamptz, uuid, uuid),
  public.sharing_admin_route(uuid, uuid) from public, anon, authenticated;
grant execute on function public.sharing_put_walk(uuid, uuid, text, integer, integer, timestamptz, timestamptz),
  public.sharing_walks(uuid, bigint), public.sharing_admin_recent(timestamptz, uuid, uuid),
  public.sharing_admin_route(uuid, uuid) to authenticated;

commit;
