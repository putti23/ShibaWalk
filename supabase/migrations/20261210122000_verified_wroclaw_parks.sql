begin;

insert into walk_discovery.parks(id, original_photos) values
  ('way/502750402', 0), ('way/401623312', 0), ('way/1053454083', 0)
on conflict (id) do nothing;

insert into review_walk_discovery.parks(id, original_photos) values
  ('way/502750402', 0), ('way/401623312', 0), ('way/1053454083', 0)
on conflict (id) do nothing;

commit;
