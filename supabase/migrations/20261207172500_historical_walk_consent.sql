begin;

alter table walk_sharing.profiles
  drop constraint profiles_consent_version_check,
  add constraint profiles_consent_version_check check (consent_version in (1, 2));

create or replace function public.sharing_profile(p_name text, p_consent_version integer) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is null or p_consent_version is null or p_consent_version not in (1, 2) then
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
    on conflict (id) do update set
      display_name = excluded.display_name,
      consent_version = greatest(profiles.consent_version, excluded.consent_version),
      consent_at = case when excluded.consent_version > profiles.consent_version then now() else profiles.consent_at end;
end;
$$;

create function public.sharing_put_historical_walk(p_dog uuid, p_id uuid, p_ciphertext text,
  p_elapsed integer, p_distance integer, p_started timestamptz, p_ended timestamptz)
returns boolean language plpgsql security definer set search_path = '' as $$
begin
  if not exists (
    select 1 from walk_sharing.profiles p join walk_sharing.dogs d on d.creator = p.id
    where p.id = auth.uid() and d.id = p_dog and p.consent_version = 2
  ) then raise exception 'history import requires current consent and a personal group' using errcode = '42501'; end if;
  return public.sharing_put_walk(p_dog, p_id, p_ciphertext, p_elapsed, p_distance, p_started, p_ended);
end;
$$;

revoke all on function public.sharing_put_historical_walk(uuid, uuid, text, integer, integer, timestamptz, timestamptz)
  from public, anon, authenticated;
grant execute on function public.sharing_put_historical_walk(uuid, uuid, text, integer, integer, timestamptz, timestamptz)
  to authenticated;

commit;
