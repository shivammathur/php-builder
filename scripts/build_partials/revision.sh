# shellcheck shell=bash
# All package jobs for a series start with the same published build.
published_manifest() {
  local series=$1 manifest tags
  if manifest=$(gh release download "$series" -p "php$series.manifest" -O -); then
    [[ -n $manifest ]] || return 1
    printf '%s\n' "$manifest"
    return
  fi
  # Only a new series may start without a manifest.
  tags=$(gh release list --limit 100 --json tagName --jq '.[].tagName') || return 1
  ! grep -Fxq "$series" <<< "$tags"
}

latest_stable_build() {
  awk '$2 ~ /^[0-9]+\.[0-9]+\.[0-9]+(-[1-9][0-9]*)?$/ {print $2}' | sort -V | tail -1
}

next_stable_build() {
  local patch=$1 previous=$2
  case "$previous" in
    "$patch") echo "$patch-1" ;;
    "$patch"-*) echo "$patch-$((${previous##*-} + 1))" ;;
    *) echo "$patch" ;;
  esac
}
