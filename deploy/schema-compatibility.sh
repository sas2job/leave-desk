read_schema_generation() {
  generation_file=$1
  generation_label=$2

  if [ ! -f "$generation_file" ] || [ -L "$generation_file" ]; then
    echo "Missing or unsafe $generation_label: $generation_file" >&2
    return 1
  fi

  generation_value=$(cat "$generation_file") || return 1
  case "$generation_value" in
    "" | *[!0-9]*)
      echo "Invalid $generation_label: $generation_file" >&2
      return 1
      ;;
  esac
  if [ "${#generation_value}" -ne 14 ]; then
    echo "Invalid $generation_label: $generation_file" >&2
    return 1
  fi

  printf '%s\n' "$generation_value"
}

read_schema_rollback_floor() {
  floor_file=$1/schema-rollback-floor
  if [ -e "$floor_file" ] || [ -L "$floor_file" ]; then
    read_schema_generation "$floor_file" "schema rollback floor"
  else
    printf '%s\n' 00000000000000
  fi
}

check_schema_compatibility() {
  if [ "$1" -lt "$2" ]; then
    echo "Release schema compatibility $1 below rollback floor $2" >&2
    return 1
  fi
}
