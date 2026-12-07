\set ON_ERROR_STOP on
begin;

-- Deliberately use synthetic subjects and roll back every record.
insert into auth.users (id) values
 ('00000000-0000-4000-8000-000000000001'),
 ('00000000-0000-4000-8000-000000000002'),
 ('00000000-0000-4000-8000-000000000003');
insert into walk_sharing.administrators (user_id) values ('00000000-0000-4000-8000-000000000003');

set local role anon;
do $$
begin
  perform public.sharing_groups();
  raise exception 'anonymous request succeeded';
exception when insufficient_privilege then null;
end;
$$;

set local role authenticated;
select set_config('request.jwt.claim.sub', '00000000-0000-4000-8000-000000000001', true);
select public.sharing_profile('Test owner', 1);
select public.sharing_create_dog('10000000-0000-4000-8000-000000000001', repeat('a',124), repeat('b',64));
select public.sharing_put_walk('10000000-0000-4000-8000-000000000001',
                              '20000000-0000-4000-8000-000000000001', repeat('a',40), 200, 300);
select public.sharing_invite('10000000-0000-4000-8000-000000000001',
                              encode(sha256(convert_to(repeat('c',44), 'UTF8')), 'hex'));

select set_config('request.jwt.claim.sub', '00000000-0000-4000-8000-000000000002', true);
select public.sharing_profile('Test caregiver', 1);
do $$
begin
  begin
    perform public.sharing_walks('10000000-0000-4000-8000-000000000001', 0);
    raise exception 'uninvited caregiver could read';
  exception when insufficient_privilege then null;
  end;
  begin
    perform count(*) from walk_sharing.walks;
    raise exception 'direct table read succeeded';
  exception when insufficient_privilege then null;
  end;
  begin
    perform public.sharing_admin_stats();
    raise exception 'caregiver gained admin stats';
  exception when insufficient_privilege then null;
  end;
  begin
    perform public.sharing_admin_route('20000000-0000-4000-8000-000000000001', '10000000-0000-4000-8000-000000000001');
    raise exception 'caregiver gained admin route access';
  exception when insufficient_privilege then null;
  end;
end;
$$;

select public.sharing_join('10000000-0000-4000-8000-000000000001', repeat('c',44));
do $$
declare walk_revision bigint;
begin
  select revision into walk_revision from public.sharing_walks('10000000-0000-4000-8000-000000000001', 0)
    where id = '20000000-0000-4000-8000-000000000001' and not deleted and ciphertext is not null;
  if not found then raise exception 'invited caregiver could not see encrypted walk'; end if;
  if exists (select 1 from public.sharing_walks('10000000-0000-4000-8000-000000000001', walk_revision)) then
    raise exception 'incremental sync sent an unchanged walk';
  end if;
  begin
    perform public.sharing_delete_walk('10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000001');
    raise exception 'caregiver deleted another author’s walk';
  exception when insufficient_privilege then null;
  end;
  begin
    perform public.sharing_put_walk('10000000-0000-4000-8000-000000000001',
                                    '20000000-0000-4000-8000-000000000001', repeat('b',40), 200, 300);
    raise exception 'caregiver overwrote another author’s walk';
  exception when insufficient_privilege then null;
  end;
end;
$$;

select set_config('request.jwt.claim.sub', '00000000-0000-4000-8000-000000000001', true);
select public.sharing_invite('10000000-0000-4000-8000-000000000001',
                              encode(sha256(convert_to(repeat('e',44), 'UTF8')), 'hex'));
reset role;
update walk_sharing.invites set expires_at = now() - interval '1 second'
  where token_hash = encode(sha256(convert_to(repeat('e',44), 'UTF8')), 'hex');
set local role authenticated;

select set_config('request.jwt.claim.sub', '00000000-0000-4000-8000-000000000003', true);
select public.sharing_profile('Test administrator', 1);
do $$
begin
  begin
    perform public.sharing_join('10000000-0000-4000-8000-000000000001', repeat('c',44));
    raise exception 'invitation was reusable';
  exception when insufficient_privilege then null;
  end;
  begin
    perform public.sharing_join('10000000-0000-4000-8000-000000000001', repeat('e',44));
    raise exception 'expired invitation was accepted';
  exception when insufficient_privilege then null;
  end;
  if (public.sharing_admin_stats()->>'walks')::int <> 1 then raise exception 'incorrect administrator stats'; end if;
  if not exists (select 1 from public.sharing_admin_route('20000000-0000-4000-8000-000000000001', '10000000-0000-4000-8000-000000000001')) then
    raise exception 'administrator did not get encrypted route';
  end if;
end;
$$;

select set_config('request.jwt.claim.sub', '00000000-0000-4000-8000-000000000001', true);
select public.sharing_delete_walk('10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000001');
select public.sharing_delete_walk('10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000001');
do $$
begin
  if public.sharing_put_walk('10000000-0000-4000-8000-000000000001',
    '20000000-0000-4000-8000-000000000001', repeat('a',40), 200, 300) then
    raise exception 'a delayed retry resurrected a walk';
  end if;
end;
$$;
select public.sharing_put_walk('10000000-0000-4000-8000-000000000001',
                              '20000000-0000-4000-8000-000000000002', repeat('b',40), 330, 480);

reset role;
delete from auth.users where id = '00000000-0000-4000-8000-000000000001';
set local role authenticated;
select set_config('request.jwt.claim.sub', '00000000-0000-4000-8000-000000000002', true);
do $$
begin
  if (select count(*) from public.sharing_walks('10000000-0000-4000-8000-000000000001', 0)
      where deleted and ciphertext is null and author is null) <> 2 then
    raise exception 'account erasure did not supply scrubbed tombstones to group';
  end if;
end;
$$;

select set_config('request.jwt.claim.sub', '00000000-0000-4000-8000-000000000001', true);
do $$
begin
  begin
    perform public.sharing_walks('10000000-0000-4000-8000-000000000001', 0);
    raise exception 'deleted account could read a group with its previous JWT subject';
  exception when insufficient_privilege then null;
  end;
end;
$$;

rollback;
