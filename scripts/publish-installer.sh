#!/usr/bin/env bash
set -euo pipefail

wait_for_jobs() {
  local pid status=0
  for pid in "$@"; do wait "$pid" || status=1; done
  return "$status"
}

# Use the same set of published PHP releases for metadata and uploads.
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
releases=$(gh api --paginate 'repos/{owner}/{repo}/releases?per_page=100' \
  --jq '.[] | select(.draft == false) | .tag_name | select(test("^[0-9]+[.][0-9]+$"))')
pids=()
while read -r series; do
  [[ $series =~ ^[0-9]+\.[0-9]+$ ]] || exit 1
  bash scripts/retry.sh 3 3 gh release download "$series" -p "php$series.log" -p "php$series.manifest" --clobber -D "$work" &
  pids+=("$!")
done <<< "$releases"
wait_for_jobs "${pids[@]}"

# Don't publish a stale installer if the release that triggered this job is missing.
IFS=' ' read -ra versions <<< "${PHP_LIST:?}"
for series in "${versions[@]}"; do
  [[ $series =~ ^[0-9]+\.[0-9]+$ && -s $work/php$series.log ]] || exit 1
done

# Accept only the version and commit formats written by release.sh.
while read -r series; do
  log="$work/php$series.log"
  version=$(<"$log")
  version=${version#php-}
  if [[ $version != "$series".* || ! $version =~ ^[0-9]+\.[0-9]+\.[0-9]+((alpha|beta|RC)[0-9]+)?(-dev)?$ ]]; then
    echo "Invalid version in $log" >&2
    exit 1
  fi
  # Older builds only identify the stable patch shared by all targets.
  if [[ ! -s $work/php$series.manifest ]]; then
    if [[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then printf '  [%s]=%s\n' "$series" "$version"; fi
    continue
  fi
  declare -A builds=()
  entries=()
  while read -r target patch commit; do
    [[ $target =~ ^([0-9]+\.[0-9]+)(-zts)?(-asan)?\+(ubuntu|debian)[0-9]+(\.[0-9]+)?(_arm64)?$ &&
       ${BASH_REMATCH[1]} = "$series" && $patch = "$series".* ]] || exit 1
    if [[ $patch =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[1-9][0-9]*)?$ ]]; then
      [[ -z $commit ]] || exit 1
    else
      [[ $patch =~ ^[0-9]+\.[0-9]+\.[0-9]+((alpha|beta|RC)[0-9]+)?(-dev)?$ && $commit =~ ^[0-9a-f]{40}$ ]] || exit 1
    fi
    build="$patch${commit:+ $commit}"
    builds[$build]=1
    entries+=("  [$target]=\"$build\"")
  done < "$work/php$series.manifest"
  # Partial rebuilds may leave targets on different revisions or commits.
  if (( ${#builds[@]} == 1 )); then
    if [[ $build = *' '* ]]; then
      printf '  [%s]="%s"\n' "$series" "$build"
    else
      printf '  [%s]=%s\n' "$series" "$build"
    fi
  else
    printf '%s\n' "${entries[@]}"
  fi
done <<< "$releases" > "$work/versions"

[[ $(grep -c '^  # @PHP_VERSIONS@$' scripts/install.sh) = 1 ]] || exit 1
sed -e "/^  # @PHP_VERSIONS@$/r $work/versions" -e '/^  # @PHP_VERSIONS@$/d' scripts/install.sh > "$work/install.sh"
bash -n "$work/install.sh"

pids=()
while read -r series; do
  bash scripts/retry.sh 5 5 gh release upload "$series" "$work/install.sh" --clobber &
  pids+=("$!")
done <<< "$releases"
wait_for_jobs "${pids[@]}"
