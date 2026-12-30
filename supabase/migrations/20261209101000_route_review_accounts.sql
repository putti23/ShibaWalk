begin;

create schema live_rpc;
revoke all on schema live_rpc from public, anon, authenticated;

-- Reviewers represent normal caregivers. Demo fixtures are seeded by an operator.
alter table review_walk_sharing.administrators add constraint no_review_administrators check (false);

-- The auth service owns app metadata. An end user can edit user metadata only.
create function live_rpc.classify_account(metadata jsonb) returns text
language sql immutable set search_path = '' as $$
  select case
    when metadata -> 'shibawalk_review' = 'true'::jsonb then 'review'
    when metadata ->> 'provider' = 'apple' then 'live'
  end;
$$;
revoke all on function live_rpc.classify_account(jsonb) from public, anon, authenticated;

create function live_rpc.account_scope() returns text
language sql stable security definer set search_path = '' as $$
  select live_rpc.classify_account(u.raw_app_meta_data) from auth.users u where u.id = auth.uid();
$$;
revoke all on function live_rpc.account_scope() from public, anon, authenticated;

create function public.sharing_is_review() returns boolean
language sql stable security definer set search_path = '' as $$
  select coalesce(live_rpc.account_scope() = 'review', false);
$$;
revoke all on function public.sharing_is_review() from public, anon, authenticated;
grant execute on function public.sharing_is_review() to authenticated;

-- Preserve the existing RPC names, parameter names, defaults, and return types.
-- There is no client-supplied scope. Separate schemas also isolate constraints,
-- foreign keys, revision counters, and route-search indexes.
do $$
declare
  routine record;
  signature text;
  call_arguments text;
  command text;
  result_type text;
  finish text;
  body text;
  twin oid;
begin
  for routine in
    select p.oid, p.proname, p.pronargs, p.proretset, p.provolatile
    from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public' and p.prokind = 'f'
      and p.proname ~ '^(sharing|discovery)_' and p.proname <> 'sharing_is_review'
  loop
    signature := pg_get_function_identity_arguments(routine.oid);
    select p.oid into twin from pg_catalog.pg_proc p
      join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'review_rpc' and p.proname = routine.proname
        and pg_get_function_identity_arguments(p.oid) = signature;
    if twin is null or pg_get_function_arguments(twin) <> pg_get_function_arguments(routine.oid)
        or pg_get_function_result(twin) <> pg_get_function_result(routine.oid) then
      raise exception 'Missing or incompatible review RPC: %(%)', routine.proname, signature;
    end if;
    select coalesce(string_agg('$' || argument, ', ' order by argument), '') into call_arguments
      from generate_series(1, routine.pronargs) as positions(argument);
    result_type := pg_get_function_result(routine.oid);
    command := case when result_type = 'void' then 'perform '
      when routine.proretset then 'return query select * from ' else 'return ' end;
    finish := case when result_type = 'void' then 'return;' else '' end;
    body := format($body$
      declare scope text := live_rpc.account_scope();
      begin
        if scope = 'review' then
          %sreview_rpc.%I(%s); %s
        elsif scope = 'live' then
          %slive_rpc.%I(%s); %s
        else
          raise exception 'ShibaWalk account required' using errcode = '42501';
        end if;
      end;
    $body$, command, routine.proname, call_arguments, finish, command, routine.proname, call_arguments, finish);
    execute format('alter function public.%I(%s) set schema live_rpc', routine.proname, signature);
    execute format('revoke all on function live_rpc.%I(%s) from public, anon, authenticated', routine.proname, signature);
    execute format('revoke all on function review_rpc.%I(%s) from public, anon, authenticated', routine.proname, signature);
    execute format('create function public.%I(%s) returns %s language plpgsql %s security definer set search_path = %L as %L',
      routine.proname, pg_get_function_arguments(routine.oid), pg_get_function_result(routine.oid),
      case routine.provolatile when 's' then 'stable' else 'volatile' end, '', body);
    execute format('revoke all on function public.%I(%s) from public, anon, authenticated', routine.proname, signature);
    execute format('grant execute on function public.%I(%s) to authenticated', routine.proname, signature);
  end loop;

  -- SQL bodies may call other RPCs. Move every dependency before PostgreSQL
  -- validates the rewritten definitions, regardless of catalog scan order.
  for routine in
    select p.oid from pg_catalog.pg_proc p
    where p.pronamespace = 'live_rpc'::regnamespace and p.prokind = 'f'
      and p.proname ~ '^(sharing|discovery)_'
  loop
    execute regexp_replace(pg_get_functiondef(routine.oid), 'public\.((sharing|discovery)_)', 'live_rpc.\1', 'g');
  end loop;
end;
$$;

-- The authentication directory is shared. Count only live accounts in production.
create or replace function live_rpc.sharing_admin_stats() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  perform walk_sharing.require_admin();
  return (
    select jsonb_build_object(
      'accounts', (select count(*) from auth.users u where live_rpc.classify_account(u.raw_app_meta_data) = 'live'),
      'active_accounts', (select count(*) from walk_sharing.profiles where last_app_login_at >= now() - interval '7 days'),
      'public_routes', (select count(*) from walk_discovery.routes where status = 'published'),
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

notify pgrst, 'reload schema';
commit;
