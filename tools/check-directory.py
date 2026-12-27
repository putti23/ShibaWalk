"""Validate the bundled Polish catalogs and their immutable 1.9 release seed."""
import json
from pathlib import Path
import re
import sys
from urllib.parse import urlsplit

root = Path(__file__).resolve().parents[1]
def load(name, count):
    rows = json.loads((root / 'ShibaWalk/Resources' / (name + '.json')).read_text())
    assert len({r['id'] for r in rows}) == len(rows) == count
    assert len({r['region'] for r in rows}) == 16
    for r in rows:
        assert r['name'].strip() and r['locality'].strip() and r['region']
        assert 49 <= r['latitude'] <= 54.9 and 14 <= r['longitude'] <= 24.2
    return rows

parks = load('dog-parks-poland', 595)
vets = load('veterinarians', 241)
for p in parks:
    assert re.fullmatch('(way|node|relation)/[0-9]+',p['id'])
    assert p['source'] == 'https://www.openstreetmap.org/' + p['id']
    assert p['descriptionPL'] and p['descriptionEN'] and len(p['photos']) <= 5
for v in vets:
    assert re.fullmatch('[a-z0-9-]{2,64}', v['id'])
    assert re.fullmatch(r'\+48[1-9][0-9]{8}',v['phone'])
    url = urlsplit(v['website'])
    assert url.scheme == 'https' and url.hostname and not url.username and not url.password and not url.port
    if v['id'].startswith('osm-'):
        assert v['source'] == 'https://www.openstreetmap.org/' + v['id'][4:].replace('-','/')

def literal(value):
    return "'" + value.replace("'", "''") + "'" if isinstance(value,str) else str(value)

def values(rows):
    return ',\n'.join('  (' + ', '.join(map(literal,row)) + ')' for row in rows)

# Seed both catalogs from the same public constants, never by copying user tables.
park_values = values([(p['id'],len(p['photos'])) for p in parks])
columns = ['id','name','locality','address','phone','website','latitude','longitude']
vet_values = values([[v[k] for k in columns] for v in vets])
sql = f"""-- ShibaWalk 1.9. OSM contributors, ODbL 1.0. See docs/poland.md.
begin;
set local standard_conforming_strings = on;
create temporary table shiba_parks (like walk_discovery.parks) on commit drop;
create temporary table shiba_vets (like walk_discovery.veterinarians) on commit drop;
insert into shiba_parks (id, original_photos) values
{park_values};
insert into shiba_vets ({', '.join(columns)}) values
{vet_values};
"""
for schema in ('walk_discovery','review_walk_discovery'):
    sql += f"""insert into {schema}.parks (id, original_photos)
  select id, original_photos from shiba_parks on conflict (id) do nothing;
insert into {schema}.veterinarians ({', '.join(columns)})
  select {', '.join(columns)} from shiba_vets on conflict (id) do nothing;
do $$
begin
  if exists (select * from shiba_parks except select id, original_photos from {schema}.parks)
    or exists (select * from shiba_vets except select {', '.join(columns)} from {schema}.veterinarians)
    then raise exception 'Conflicting catalog data in {schema}'; end if;
end;
$$;
"""
sql += 'commit;\n'
path = root / 'supabase/migrations/20261227120000_polish_directory.sql'
if sys.argv[1:] == ['--generate']:
    path.write_text(sql)
assert path.read_text() == sql, 'Catalog does not match the SQL seed'
print('Poland directory validated:', len(parks), 'dog parks and', len(vets), 'vets')
