-- Mimic the Auth role and JWT subject on a disposable PostgreSQL instance.
do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'anon') then create role anon; end if;
  if not exists (select 1 from pg_roles where rolname = 'authenticated') then create role authenticated; end if;
end;
$$;
create schema auth;
create table auth.users (
  id uuid primary key,
  raw_app_meta_data jsonb not null default '{"provider":"apple"}'
);
create function auth.uid() returns uuid language sql stable as $$
  select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid
$$;
grant usage on schema auth to anon, authenticated;
