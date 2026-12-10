begin;

-- Keep the favorites directory private and separate the production and review data.
do $migration$
declare
  data_schema text;
begin
  foreach data_schema in array array['walk_discovery', 'review_walk_discovery'] loop
    execute format('create table %1$I.favorites (
        account uuid not null references auth.users on delete cascade,
        route uuid not null references %1$I.routes on delete cascade,
        primary key (account, route)
      )', data_schema);
    execute format('create index favorites_by_route on %I.favorites(route)', data_schema);
    execute format('alter table %I.favorites enable row level security', data_schema);
    execute format('revoke all on %I.favorites from public, anon, authenticated', data_schema);
  end loop;
end
$migration$;

create function public.discovery_favorite_set(p_id uuid, p_saved boolean) returns void
language plpgsql security definer set search_path = '' as $$
declare
  caller uuid := auth.uid();
  scope text := live_rpc.account_scope();
  data_schema text;
begin
  if scope not in ('live', 'review') or scope is null or p_id is null or p_saved is null then
    raise exception 'ShibaWalk account required' using errcode = '42501';
  end if;
  data_schema := case scope when 'review' then 'review_walk_discovery' else 'walk_discovery' end;
  if p_saved then
    execute format('insert into %1$I.favorites(account, route)
      select $1, r.id from %1$I.routes r where r.id = $2 and r.status = ''published''
      on conflict do nothing', data_schema) using caller, p_id;
  else
    execute format('delete from %I.favorites where account = $1 and route = $2', data_schema) using caller, p_id;
  end if;
end;
$$;

create function public.discovery_favorite_status(p_id uuid) returns boolean
language plpgsql stable security definer set search_path = '' as $$
declare
  scope text := live_rpc.account_scope();
  saved boolean;
begin
  if scope not in ('live', 'review') or scope is null then
    raise exception 'ShibaWalk account required' using errcode = '42501';
  end if;
  execute format('select exists(select 1 from %I.favorites where account = $1 and route = $2)',
      case scope when 'review' then 'review_walk_discovery' else 'walk_discovery' end)
    into saved using auth.uid(), p_id;
  return saved;
end;
$$;

create function public.discovery_favorites(p_after uuid default null, p_blocked uuid[] default '{}')
returns table (id uuid, author_id uuid, title text, distance_meters integer)
language plpgsql stable security definer set search_path = '' as $$
declare
  scope text := live_rpc.account_scope();
begin
  if scope not in ('live', 'review') or scope is null or coalesce(cardinality(p_blocked), 0) > 300 then
    raise exception 'ShibaWalk account required' using errcode = '42501';
  end if;
  return query execute format('select r.id, a.public_id, left(split_part(r.description, chr(10), 1), 75), r.distance_meters
      from %1$I.favorites f join %1$I.routes r on r.id = f.route
      join %1$I.authors a on a.account = r.account
      where f.account = $1 and ($2 is null or f.route > $2) and r.status = ''published''
        and not (a.public_id = any(coalesce($3, ''{}''::uuid[])))
      order by f.route limit 20',
    case scope when 'review' then 'review_walk_discovery' else 'walk_discovery' end)
    using auth.uid(), p_after, p_blocked;
end;
$$;

create function public.discovery_favorite_apply(p_records jsonb) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if jsonb_typeof(p_records) is distinct from 'array' or jsonb_array_length(p_records) not between 1 and 20 then
    raise exception 'invalid favorites batch' using errcode = '22023';
  end if;
  perform public.discovery_favorite_set(record.id, record.saved)
    from jsonb_to_recordset(p_records) as record(id uuid, saved boolean);
end;
$$;

revoke all on function public.discovery_favorite_apply(jsonb) from public, anon, authenticated;
grant execute on function public.discovery_favorite_apply(jsonb) to authenticated;
revoke all on function public.discovery_favorite_set(uuid,boolean), public.discovery_favorite_status(uuid),
  public.discovery_favorites(uuid,uuid[]) from public, anon, authenticated;
grant execute on function public.discovery_favorite_set(uuid,boolean), public.discovery_favorite_status(uuid),
  public.discovery_favorites(uuid,uuid[]) to authenticated;

notify pgrst, 'reload schema';
commit;
