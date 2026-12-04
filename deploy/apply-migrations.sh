#!/bin/sh
set -eu

if [ "$#" -ne 0 ]; then
  echo "Usage: apply-migrations.sh" >&2
  exit 64
fi

script_directory=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P)
. "$script_directory/schema-compatibility.sh"
deployment_root=${LEAVE_DESK_DEPLOYMENT_ROOT:-$(dirname -- "$(dirname -- "$script_directory")")}
rollback_floor_file="$deployment_root/schema-rollback-floor"
release_generation=$(read_schema_generation "$script_directory/schema-compatibility" \
  "release schema compatibility")
rollback_floor=$(read_schema_rollback_floor "$deployment_root")
check_schema_compatibility "$release_generation" "$rollback_floor"

"$script_directory/compose.sh" stop web
if ! "$script_directory/compose.sh" up -d --no-deps db; then
  echo "Database service reconciliation failed; web remains stopped" >&2
  exit 1
fi
if ! "$script_directory/compose.sh" run --rm migrate; then
  echo "Database migration failed; web remains stopped" >&2
  exit 1
fi

if [ "$release_generation" -gt "$rollback_floor" ]; then
  umask 077
  rollback_floor_temporary=$(mktemp "$deployment_root/.schema-rollback-floor.XXXXXX")

  cleanup() {
    status=$?
    trap - EXIT HUP INT TERM
    if [ -n "$rollback_floor_temporary" ]; then
      rm -f -- "$rollback_floor_temporary"
    fi
    exit "$status"
  }
  trap cleanup EXIT
  trap 'exit 1' HUP INT TERM

  printf '%s\n' "$release_generation" > "$rollback_floor_temporary"
  chmod 0600 "$rollback_floor_temporary"
  sync -d "$rollback_floor_temporary"
  mv "$rollback_floor_temporary" "$rollback_floor_file"
  rollback_floor_temporary=
  sync "$deployment_root"
fi

echo "Schema rollback floor: $release_generation"
