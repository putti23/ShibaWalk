\set ON_ERROR_STOP on
begin;

insert into auth.users (id) values
 ('00000000-0000-4000-8000-000000000001'),
 ('00000000-0000-4000-8000-000000000002'),
 ('00000000-0000-4000-8000-000000000003'),
 ('00000000-0000-4000-8000-000000000004');

do $$
begin
  if has_schema_privilege('authenticated', 'walk_sharing', 'usage')
    or has_schema_privilege('anon', 'walk_sharing', 'usage')
    or exists (
      select 1 from pg_class c join pg_namespace n on n.oid = c.relnamespace
      where n.nspname = 'walk_sharing' and c.relkind = 'r'
        and (not c.relrowsecurity or has_table_privilege('authenticated', c.oid, 'select, insert, update, delete')
             or has_table_privilege('anon', c.oid, 'select, insert, update, delete'))
    ) then raise exception 'private schema policy or grants regressed'; end if;
  if exists (
    select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public' and p.proname like 'sharing\_%' escape '\'
      and (has_function_privilege('anon', p.oid, 'execute')
           or p.proconfig is null or not p.proconfig @> array['search_path=""'])
  ) then raise exception 'public sharing RPC grants or search path regressed'; end if;
end;
$$;

set local role authenticated;
select set_config('request.jwt.claim.sub', '00000000-0000-4000-8000-000000000001', true);
select public.sharing_profile('Test first walker', 1);
select public.sharing_create_dog('10000000-0000-4000-8000-000000000001', repeat('a',124), repeat('b',64));
select public.sharing_put_walk('10000000-0000-4000-8000-000000000001',
                              '20000000-0000-4000-8000-000000000001', repeat('a',40), 1200, 1000,
                              '2026-12-01 09:00:00+00', '2026-12-01 09:20:00+00');
select public.sharing_invite('10000000-0000-4000-8000-000000000001', encode(sha256(convert_to(repeat('b',44), 'UTF8')), 'hex'));
select set_config('request.jwt.claim.sub', '00000000-0000-4000-8000-000000000002', true);
select public.sharing_profile('Test second walker', 1);
select public.sharing_join('10000000-0000-4000-8000-000000000001', repeat('b',44));
select set_config('test.previous_revision', max(revision)::text, true)
  from public.sharing_walks('10000000-0000-4000-8000-000000000001', 0);
select public.sharing_put_walk('10000000-0000-4000-8000-000000000001',
                              '20000000-0000-4000-8000-000000000002', repeat('b',40), 1200, 750,
                              '2026-12-01 09:05:00+00', '2026-12-01 09:25:00+00');

do $$
begin
  if not exists (
    select 1 from public.sharing_walks('10000000-0000-4000-8000-000000000001', current_setting('test.previous_revision')::bigint)
    where id = '20000000-0000-4000-8000-000000000001' and hidden and not deleted
      and ciphertext is null and author is null and display_name = ''
  ) then raise exception 'second walker did not receive a visibility update without original data'; end if;
  if not exists (
    select 1 from public.sharing_walks('10000000-0000-4000-8000-000000000001', 0)
    where id = '20000000-0000-4000-8000-000000000002' and duplicate and ciphertext = repeat('b',40)
  ) then raise exception 'second walker did not see their own duplicate'; end if;
end;
$$;

select set_config('request.jwt.claim.sub', '00000000-0000-4000-8000-000000000001', true);
select public.sharing_invite('10000000-0000-4000-8000-000000000001', encode(sha256(convert_to(repeat('c',44), 'UTF8')), 'hex'));
do $$
begin
  if (select count(*) from public.sharing_walks('10000000-0000-4000-8000-000000000001', 0) where ciphertext is not null) <> 1
    or not exists (select 1 from public.sharing_walks('10000000-0000-4000-8000-000000000001', 0)
                   where id = '20000000-0000-4000-8000-000000000001' and not hidden and not duplicate) then
    raise exception 'first walker saw a duplicate owned by another member';
  end if;
end;
$$;

select set_config('request.jwt.claim.sub', '00000000-0000-4000-8000-000000000003', true);
select public.sharing_profile('Test caregiver', 1);
select public.sharing_join('10000000-0000-4000-8000-000000000001', repeat('c',44));
do $$
begin
  if (select array_agg(id) from public.sharing_walks('10000000-0000-4000-8000-000000000001', 0) where ciphertext is not null)
    is distinct from array['20000000-0000-4000-8000-000000000001'::uuid] then
    raise exception 'third caregiver could see duplicate route data';
  end if;
  begin
    perform public.sharing_admin_recent(null, null, null);
    raise exception 'regular caregiver could list administrator routes';
  exception when insufficient_privilege then null;
  end;
end;
$$;

select set_config('request.jwt.claim.sub', '00000000-0000-4000-8000-000000000004', true);
select public.sharing_profile('Test unrelated owner', 1);
select public.sharing_create_dog('10000000-0000-4000-8000-000000000002', repeat('d',124), repeat('e',64));
-- Same walk identifier in another dog must work independently.
select public.sharing_put_walk('10000000-0000-4000-8000-000000000002',
                              '20000000-0000-4000-8000-000000000001', repeat('f',40), 1200, 1000,
                              '2026-12-01 09:00:00+00', '2026-12-01 09:20:00+00');
do $$
begin
  if (select count(*) from public.sharing_groups()) <> 1 then raise exception 'unrelated memberships leaked'; end if;
  if (select ciphertext from public.sharing_walks('10000000-0000-4000-8000-000000000002', 0)
      where id = '20000000-0000-4000-8000-000000000001') is distinct from repeat('f',40) then
    raise exception 'same identifier in another group interfered with a walk';
  end if;
  begin
    perform public.sharing_walks('10000000-0000-4000-8000-000000000001', 0);
    raise exception 'unrelated owner saw another group';
  exception when insufficient_privilege then null;
  end;
  begin
    perform public.sharing_put_walk('10000000-0000-4000-8000-000000000001',
        '20000000-0000-4000-8000-000000000004', repeat('z',40), 1200, 1000,
        '2026-12-01 09:00:00+00', '2026-12-01 09:20:00+00');
    raise exception 'unrelated owner could write in another group';
  exception when insufficient_privilege then null;
  end;
end;
$$;

select set_config('request.jwt.claim.sub', '00000000-0000-4000-8000-000000000001', true);
select public.sharing_put_walk('10000000-0000-4000-8000-000000000001',
                              '20000000-0000-4000-8000-000000000005', repeat('g',40), 1200, 1000,
                              '2026-12-01 10:00:00+00', '2026-12-01 10:20:00+00');
select public.sharing_put_walk('10000000-0000-4000-8000-000000000001',
                              '20000000-0000-4000-8000-000000000006', repeat('h',40), 1200, 1000,
                              '2026-12-01 11:00:00+00', '2026-12-01 11:20:00+00');

select set_config('request.jwt.claim.sub', '00000000-0000-4000-8000-000000000002', true);
select public.sharing_put_walk('10000000-0000-4000-8000-000000000001',
                              '20000000-0000-4000-8000-000000000003', repeat('c',40), 1200, 749,
                              '2026-12-01 10:00:00+00', '2026-12-01 10:20:00+00');
select public.sharing_put_walk('10000000-0000-4000-8000-000000000001',
                              '20000000-0000-4000-8000-000000000004', repeat('d',40), 1200, 1000,
                              '2026-12-01 11:05:01+00', '2026-12-01 11:25:01+00');
select set_config('request.jwt.claim.sub', '00000000-0000-4000-8000-000000000003', true);
do $$
begin
  if (select count(*) from public.sharing_walks('10000000-0000-4000-8000-000000000001', 0) where ciphertext is not null) <> 5 then
    raise exception 'a route below the overlap or distance threshold was hidden';
  end if;
end;
$$;

select set_config('request.jwt.claim.sub', '00000000-0000-4000-8000-000000000001', true);
select public.sharing_delete_walk('10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000001');
select set_config('request.jwt.claim.sub', '00000000-0000-4000-8000-000000000003', true);
do $$
begin
  if not exists (
    select 1 from public.sharing_walks('10000000-0000-4000-8000-000000000001', 0)
    where id = '20000000-0000-4000-8000-000000000002' and not hidden and not duplicate and ciphertext = repeat('b',40)
  ) then raise exception 'second walk was not promoted after deletion of the original'; end if;
end;
$$;

rollback;
