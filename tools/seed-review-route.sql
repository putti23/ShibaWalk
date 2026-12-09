\set ON_ERROR_STOP on
-- Run on the new shared database only. Pass the UUID of an Auth account
-- with app_metadata.shibawalk_review=true as the psql variable review_author.
begin;
select set_config('shibawalk.review_seed_author', :'review_author', true);
do $$
declare author_id uuid := current_setting('shibawalk.review_seed_author')::uuid;
begin
  if not exists (select from auth.users u where u.id = author_id
                 and live_rpc.classify_account(u.raw_app_meta_data) = 'review') then
    raise exception 'Sample author must be a designated review account';
  end if;
  insert into review_walk_sharing.profiles(id, display_name, consent_version, account_terms_at)
    values (author_id, 'ShibaWalk demo', 0, now()) on conflict (id) do nothing;
  insert into review_walk_discovery.authors(account) values (author_id) on conflict (account) do nothing;
  insert into review_walk_discovery.routes
    (account, local_walk, description, distance_meters, latitude, longitude, segments, status)
  values (author_id, '40ff3d61-5f48-4600-9f7d-71d916d2bef8', 'Vistula riverside sample walk (demonstration route)',
    950, 50.0550, 19.9216, '[[[50.0550,19.9216],[50.0563,19.9180],[50.0578,19.9164],[50.0592,19.9132],[50.0607,19.9125]]]', 'published')
  on conflict (account, local_walk) do nothing;
end;
$$;
commit;
