\set ON_ERROR_STOP on
begin;

insert into auth.users (id) values
 ('00000000-0000-4000-8000-000000000001'),
 ('00000000-0000-4000-8000-000000000002');

set local role authenticated;
select set_config('request.jwt.claim.sub', '00000000-0000-4000-8000-000000000001', true);
select public.sharing_profile('Test owner', 1);
select public.sharing_create_dog('10000000-0000-4000-8000-000000000001', repeat('a',124), repeat('b',64));

do $$
begin
  begin
    perform public.sharing_put_historical_walk('10000000-0000-4000-8000-000000000001',
      '20000000-0000-4000-8000-000000000001', repeat('a',40), 1200, 1000, '2026-07-01 09:00:00+00', '2026-07-01 09:20:00+00');
    raise exception 'old consent allowed historical upload';
  exception when insufficient_privilege then null;
  end;
end;
$$;

select public.sharing_profile('Test owner', 2);
select public.sharing_profile('Test owner', 1);
select public.sharing_invite('10000000-0000-4000-8000-000000000001',
  encode(sha256(convert_to(repeat('c',44), 'UTF8')), 'hex'));

select set_config('request.jwt.claim.sub', '00000000-0000-4000-8000-000000000002', true);
select public.sharing_profile('Test other caregiver', 2);
select public.sharing_join('10000000-0000-4000-8000-000000000001', repeat('c',44));

do $$
begin
  begin
    perform public.sharing_put_historical_walk('10000000-0000-4000-8000-000000000001',
      '20000000-0000-4000-8000-000000000001', repeat('b',40), 1200, 1000, '2026-07-01 09:00:00+00', '2026-07-01 09:20:00+00');
    raise exception 'historical upload to another owner group succeeded';
  exception when insufficient_privilege then null;
  end;
end;
$$;

select set_config('request.jwt.claim.sub', '00000000-0000-4000-8000-000000000001', true);
do $$
begin
  if not public.sharing_put_historical_walk('10000000-0000-4000-8000-000000000001',
      '20000000-0000-4000-8000-000000000001', repeat('a',40), 1200, 1000, '2026-07-01 09:00:00+00', '2026-07-01 09:20:00+00') then
    raise exception 'historical upload with new consent failed';
  end if;
  if not public.sharing_put_historical_walk('10000000-0000-4000-8000-000000000001',
      '20000000-0000-4000-8000-000000000001', repeat('b',40), 1200, 1000, '2026-07-01 09:00:00+00', '2026-07-01 09:20:00+00') then
    raise exception 'retrying historical upload failed';
  end if;
  if (select count(*) from public.sharing_walks('10000000-0000-4000-8000-000000000001', 0)
      where ciphertext = repeat('a',40)) <> 1 then raise exception 'historical retry created or mutated a walk'; end if;
end;
$$;
rollback;
