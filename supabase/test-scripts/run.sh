#!/usr/bin/env bash
set -euo pipefail

case "${PGDATABASE:-}" in
  shibawalk_test|shibawalk_test_*) ;;
  *) printf 'Use an empty, disposable database named shibawalk_test or shibawalk_test_*\n' >&2; exit 2 ;;
esac
repo_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
run_psql() { psql -X -q -v ON_ERROR_STOP=1 "$@"; }

python3 "$repo_dir/tools/generate-review-schema.py" --check
python3 "$repo_dir/tools/check-directory.py"
run_psql -f "$repo_dir/supabase/test-scripts/bootstrap.sql"
for migration in "$repo_dir"/supabase/migrations/*.sql; do
  run_psql -f "$migration"
done
run_psql -f "$repo_dir/supabase/test-scripts/walk_sharing.sql"
run_psql -f "$repo_dir/supabase/test-scripts/shared_outings.sql"
run_psql -f "$repo_dir/supabase/test-scripts/historical_walks.sql"
run_psql -f "$repo_dir/supabase/test-scripts/public_discovery.sql"
run_psql -f "$repo_dir/supabase/test-scripts/accounts_and_community.sql"
run_psql -f "$repo_dir/supabase/test-scripts/review_isolation.sql"
run_psql -f "$repo_dir/supabase/test-scripts/dogs_and_favorites.sql"
run_psql -f "$repo_dir/supabase/test-scripts/dog_directory_and_veterinarians.sql"
printf 'Database access, sharing, public discovery and community checks passed.\n'
