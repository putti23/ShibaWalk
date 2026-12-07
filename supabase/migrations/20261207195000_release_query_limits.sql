begin;

-- Keep the five-entry history ordered by the recorded activity date, even after an archive import.
create index current_group_walks_by_activity on walk_sharing.walks
  (dog_id, (coalesce(started_at, uploaded_at)) desc, id desc) where deleted_at is null;

create function public.sharing_walks_history(p_dog uuid, p_before_time timestamptz default null, p_before_id uuid default null)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare head bigint;
begin
  perform walk_sharing.require_member(p_dog);
  if (p_before_time is null) <> (p_before_id is null) then
    raise exception 'invalid history cursor' using errcode = '22023';
  end if;
  select revision into head from walk_sharing.dogs where id = p_dog;
  return (
    with visible as materialized (
      select w.id, w.dog_id, w.author, w.ciphertext, w.revision, w.duplicate_of,
        coalesce(w.started_at, w.uploaded_at) as activity_time
      from walk_sharing.walks w
      where w.dog_id = p_dog and w.deleted_at is null and w.revision <= head
        and (p_before_time is null or (coalesce(w.started_at, w.uploaded_at), w.id) < (p_before_time, p_before_id))
        and (w.author = auth.uid() or (w.duplicate_of is null and not exists (
          select 1 from walk_sharing.walks mine
          where mine.dog_id = w.dog_id and mine.duplicate_of = w.id and mine.author = auth.uid() and mine.deleted_at is null
        )))
      order by activity_time desc, w.id desc limit 6
    ), ranked as (
      select v.*, row_number() over activity as index,
        sum(octet_length(v.ciphertext) + 1024) over activity as bytes
      from visible v window activity as (order by v.activity_time desc, v.id desc)
    ), page as (
      select w.id, w.dog_id, w.author, p.display_name, w.ciphertext, w.revision,
        false as deleted, false as hidden, w.duplicate_of is not null as duplicate, w.activity_time
      from ranked w join walk_sharing.profiles p on p.id = w.author where w.index <= 5 and w.bytes <= 10000000
    )
    select jsonb_build_object('head', head,
      'older', case when (select count(*) from visible) > (select count(*) from page) then
        (select jsonb_build_object('time', activity_time, 'id', id) from page order by activity_time, id limit 1) end,
      'rows', coalesce((select jsonb_agg(to_jsonb(page) - 'activity_time' order by activity_time desc, id desc) from page), '[]'::jsonb))
  );
end;
$$;

create or replace function public.sharing_walks(p_dog uuid, p_after bigint)
returns table (id uuid, dog_id uuid, author uuid, display_name text, ciphertext text, revision bigint,
               deleted boolean, hidden boolean, duplicate boolean)
language plpgsql stable security definer set search_path = '' as $$
begin
  perform walk_sharing.require_member(p_dog);
  return query
    with candidates as materialized (
      select w.* from walk_sharing.walks w where w.dog_id = p_dog and w.revision > p_after
      order by w.revision limit 10
    ), visibility as (
      select c.*,
        c.deleted_at is null and (c.author = auth.uid() or (c.duplicate_of is null and not exists (
          select 1 from walk_sharing.walks mine
          where mine.dog_id = c.dog_id and mine.duplicate_of = c.id and mine.author = auth.uid() and mine.deleted_at is null
        ))) as visible
      from candidates c
    ), budgeted as (
      select v.*, sum(case when v.visible then octet_length(v.ciphertext) else 0 end + 1024)
        over (order by v.revision) as bytes
      from visibility v
    )
    select b.id, b.dog_id,
           case when b.visible then b.author end,
           case when b.visible then p.display_name else '' end,
           case when b.visible then b.ciphertext end,
           b.revision, b.deleted_at is not null, b.deleted_at is null and not b.visible,
           b.visible and b.duplicate_of is not null
    from budgeted b left join walk_sharing.profiles p on p.id = b.author
    where b.bytes <= 10000000 order by b.revision;
end;
$$;
revoke all on function public.sharing_walks_history(uuid,timestamptz,uuid) from public, anon, authenticated;
grant execute on function public.sharing_walks_history(uuid,timestamptz,uuid) to authenticated;

commit;
