#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=scripts/build_partials/revision.sh
. "$(dirname "${BASH_SOURCE[0]}")/build_partials/revision.sh"

wait_for_jobs() {
  local pid status=0
  for pid in "$@"; do wait "$pid" || status=1; done
  return "$status"
}

# Use the same set of published PHP releases for metadata and uploads.
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
# shellcheck disable=SC2016
gh api --paginate 'repos/{owner}/{repo}/releases?per_page=100' \
  --jq '.[] | select(.draft == false and (.tag_name | test("^[0-9]+[.][0-9]+$"))) |
    .tag_name as $tag | ("", .assets[].name) | [$tag, .] | @tsv' > "$work/assets"
releases=$(cut -f1 "$work/assets" | sort -u)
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
  manifest="$work/php$series.manifest"
  if [[ ! -s $log || ! -s $manifest ]] || ! version=$(manifest_version "$series" < "$manifest") ||
     [[ $(<"$log") != "$version" ]]; then
    echo "Missing, invalid or inconsistent PHP $series release metadata" >&2
    exit 1
  fi
  # Debian 11 was retired before these manifests were introduced.
  awk -v series="$series" '$1 == series && $2 ~ /^php_[0-9.]+(-zts)?(-asan)?[+]/ && $2 !~ /[+]debian11[.]/ {print $2}' "$work/assets" |
    sort > "$work/packages"
  if ! diff -u "$work/packages" <(awk '{print "php_" $1 ".tar.zst"}' "$manifest" | sort) >&2; then
    echo "PHP $series manifest does not cover the published packages" >&2
    exit 1
  fi
  declare -A builds=()
  entries=()
  while read -r target patch commit; do
    build="$patch${commit:+ $commit}"
    builds[$build]=1
    entries+=("  [$target]=\"$build\"")
  done < "$manifest"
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
