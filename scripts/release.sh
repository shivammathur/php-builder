#!/usr/bin/env bash

# shellcheck source=scripts/build_partials/revision.sh
. "$(dirname "${BASH_SOURCE[0]}")/build_partials/revision.sh" || exit 1

# Function to update the build log
log_build() {
  gh release download "$PHP_VERSION" -p "build.log" || true
  date '+%Y.%m.%d' | sudo tee -a build.log
  metadata+=("./build.log")
}

# Verify the files that install.sh will use, including the debug packages.
package_identity() (
  local archive=$1 variant=$2 plan=$3 root version commit='' build hash expected
  root=$(mktemp -d) || exit 1
  trap 'rm -rf "$root"' EXIT
  tar -I zstd -xf "$archive" -C "$root" --wildcards './usr/include/php/*/main/php_version.h' \
    "./etc/php/$PHP_VERSION/*" "./usr/bin/php$PHP_VERSION" || exit 1
  version=$(sed -nE 's/^#define PHP_VERSION "([^"]+)"$/\1/p' "$root"/usr/include/php/*/main/php_version.h) || exit 1
  if [[ ! $version =~ ^[0-9]+\.[0-9]+\.[0-9]+((alpha|beta|RC)[0-9]+)?(-dev)?$ || $version != "$PHP_VERSION".* ]]; then
    echo "Invalid PHP $PHP_VERSION version in $archive: $version" >&2
    exit 1
  fi
  if [[ ! $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    commit=$(<"$root/etc/php/$PHP_VERSION/COMMIT") || exit 1
    [[ $commit =~ ^[0-9a-f]{40}$ ]] || { echo "Invalid commit in $archive" >&2; exit 1; }
  fi
  build=$(build_version "$version" "$commit" "$plan")
  hash=$(sha256sum "$root/usr/bin/php$PHP_VERSION") || exit 1
  expected="$build$variant${commit:+ $commit} ${hash%% *}"
  if [[ $(<"$root/etc/php/$PHP_VERSION/.php-builder-manifest") != "$expected" ]]; then
    echo "Unexpected manifest in $archive (expected $expected)" >&2
    exit 1
  fi
  echo "$version $build${commit:+ $commit} ${hash%% *}"
)

# Only advance the published revision when rebuilding the complete series.
log_version() {
  local asset target variant previous builds identity version release new_version='' merged
  local -a targets=() entries=() requested=()
  local -A packages=() identities=()
  previous=$(published_manifest "$PHP_VERSION") || return 1
  for asset in "${assets[@]}"; do
    target=${asset##*/php_}
    target=${target%.tar.zst}
    [[ $target = *-extensions-cache+* ]] && continue
    [[ $target =~ ^[0-9]+\.[0-9]+(-zts)?(-asan|-dbgsym)?\+(ubuntu|debian)[0-9]+(\.[0-9]+)?(_arm64)?$ &&
       ! ${packages[$target]+set} ]] || { echo "Invalid or duplicate package $asset" >&2; return 1; }
    packages[$target]=$asset
    if [[ $target != *-dbgsym+* ]]; then targets+=("$target"); fi
  done
  if (( ! ${#targets[@]} )); then
    echo "No runtime packages for PHP $PHP_VERSION" >&2
    return 1
  fi
  if [[ -v PHP_TARGETS ]]; then
    read -ra requested <<< "$PHP_TARGETS"
    if ! diff -u <(printf '%s\n' "${requested[@]}" | awk -v v="$PHP_VERSION" 'index($1,v)==1' | sort) \
                 <(printf '%s\n' "${targets[@]}" | sort); then
      echo "Incomplete PHP $PHP_VERSION build matrix" >&2
      return 1
    fi
  fi
  builds=$(planned_builds "$previous" "${targets[*]}") || return 1
  for target in "${!packages[@]}"; do
    variant=${target%%+*}
    identity=$(package_identity "${packages[$target]}" "${variant#"$PHP_VERSION"}" "$builds") || return 1
    identities[$target]=$identity
    version=${identity%% *}
    release=${identity#* }
    release=${release% *}
    if [[ -n $new_version && $new_version != "$version" ]]; then
      echo "PHP $PHP_VERSION packages disagree: $new_version and $version ($target)" >&2
      return 1
    fi
    new_version=$version
    if [[ $target = *-dbgsym+* ]]; then
      [[ ${packages[${target/-dbgsym/}]+set} ]] || { echo "Orphan debug package $target" >&2; return 1; }
    else
      if [[ -v PHP_TARGETS && $target != *-asan+* && ! ${packages[${target/+/-dbgsym+}]+set} ]]; then
        echo "Missing debug package for $target" >&2
        return 1
      fi
      entries+=("$target $release")
    fi
  done
  for target in "${!identities[@]}"; do
    if [[ $target = *-dbgsym+* && ${identities[$target]} != "${identities[${target/-dbgsym/}]}" ]]; then
      echo "Debug and runtime packages disagree for $target" >&2
      return 1
    fi
  done
  merged=$(printf '%s\n' "${entries[@]}" "$previous" | awk 'NF && !seen[$1]++' | sort)
  local old_log new_log
  new_log=$(manifest_version "$PHP_VERSION" <<< "$merged") || return 1
  if [[ -n $previous ]]; then
    old_log=$(manifest_version "$PHP_VERSION" <<< "$previous") || return 1
    if [[ $old_log = php-* && $(printf '%s\n' "$old_log" "$new_log" | sort -V | tail -1) != "$new_log" ]]; then
      echo "Refusing to roll PHP $PHP_VERSION back from $old_log to $new_log" >&2
      return 1
    fi
  fi
  printf '%s\n' "$new_log" > "php$PHP_VERSION.log" || return 1
  printf '%s\n' "$merged" > "php$PHP_VERSION.manifest" || return 1
  metadata+=("./php$PHP_VERSION.log" "./php$PHP_VERSION.manifest")
}

# Exit if commit message has skip-release.
[[ "$GITHUB_MESSAGE" = *skip-release* ]] && exit 0;

# Remove intermediate builds.
rm -rf ./builds/php-sapi* ./builds/php-base* ./builds/php-extensions*

IFS=' ' read -r -a PHP_VERSIONS <<<"${PHP_LIST:?}"
for PHP_VERSION in "${PHP_VERSIONS[@]}"; do
  # Build assets array with builds.
  shopt -s nullglob
  assets=()
  metadata=()
  if [ "${EXTENSIONS_CACHE_ONLY:-false}" = true ]; then
    assets=(./builds/*/php_"$PHP_VERSION"-extensions-cache+*.tar.zst
            ./builds/*/php_"$PHP_VERSION"-zts-extensions-cache+*.tar.zst
            ./builds/*/php_"$PHP_VERSION"-asan-extensions-cache+*.tar.zst
            ./builds/*/php_"$PHP_VERSION"-zts-asan-extensions-cache+*.tar.zst)
    [ "${#assets[@]}" -gt 0 ] || { echo "No extension caches for PHP $PHP_VERSION" >&2; exit 1; }
  else
    for asset in ./builds/*/php_"$PHP_VERSION"*.tar.zst; do
      assets+=("$asset")
    done
  fi
  shopt -u nullglob
  if [ "${#assets[@]}" -eq 0 ]; then
    echo "No packages for PHP $PHP_VERSION" >&2
    exit 1
  else
    # Update logs.
    if [ "${EXTENSIONS_CACHE_ONLY:-false}" != true ]; then
      log_version || exit 1
      log_build
    fi

    # Create or update release.
    if ! gh release view "$PHP_VERSION"; then
      bash scripts/retry.sh 5 5 gh release create "$PHP_VERSION" "${assets[@]}" -t "$PHP_VERSION" -n "$PHP_VERSION" || exit 1
    else
      bash scripts/retry.sh 5 5 gh release upload "$PHP_VERSION" "${assets[@]}" --clobber || exit 1
    fi
    if (( ${#metadata[@]} )); then
      bash scripts/retry.sh 5 5 gh release upload "$PHP_VERSION" "${metadata[@]}" --clobber || exit 1
    fi
  fi
done
