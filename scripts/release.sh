#!/usr/bin/env bash

# shellcheck source=scripts/build_partials/revision.sh
. "$(dirname "${BASH_SOURCE[0]}")/build_partials/revision.sh" || exit 1

# Function to update the build log
log_build() {
  gh release download "$PHP_VERSION" -p "build.log" || true
  date '+%Y.%m.%d' | sudo tee -a build.log
  assets+=("./build.log")
}

# Record the version actually packaged, even if upstream advances before release.
log_version() {
  local asset package_version target commit previous new_version='' build='' packaged variant
  local entries=()
  previous=$(published_manifest "$PHP_VERSION") || return 1
  for asset in "${assets[@]}"; do
    case "${asset##*/}" in
      php_"$PHP_VERSION"+*.tar.zst|php_"$PHP_VERSION"-zts+*.tar.zst|php_"$PHP_VERSION"-asan+*.tar.zst|php_"$PHP_VERSION"-zts-asan+*.tar.zst) ;;
      *) continue ;;
    esac
    package_version=$(set -o pipefail; tar -I zstd -xOf "$asset" --wildcards './usr/include/php/*/main/php_version.h' |
      sed -nE 's/^#define PHP_VERSION "([^"]+)"$/\1/p') || return 1
    if [[ ! "$package_version" =~ ^[0-9]+\.[0-9]+\.[0-9]+((alpha|beta|RC)[0-9]+)?(-dev)?$ ]] ||
       [[ "$package_version" != "$PHP_VERSION".* ]]; then
      echo "Invalid PHP $PHP_VERSION version in $asset: $package_version" >&2
      return 1
    fi
    if [ -n "$new_version" ] && [ "$new_version" != "$package_version" ]; then
      echo "PHP $PHP_VERSION packages disagree: $new_version and $package_version ($asset)" >&2
      return 1
    fi
    new_version=$package_version
    target=${asset##*/php_}
    commit=''
    if [[ $package_version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
      if [[ -z $build ]]; then
        build=$(next_stable_build "$package_version" "$(latest_stable_build <<< "$previous")")
      fi
      # Another workflow may have published this revision while the packages built.
      packaged=$(tar -I zstd -xOf "$asset" "./etc/php/$PHP_VERSION/.php-builder-manifest") || return 1
      variant=${target%%+*}
      if [[ $packaged != "$build${variant#"$PHP_VERSION"}" ]]; then
        echo "Unexpected manifest in $asset: $packaged (expected $build)" >&2
        return 1
      fi
      package_version=$build
    else
      commit=$(tar -I zstd -xOf "$asset" "./etc/php/$PHP_VERSION/COMMIT") || return 1
      if [[ ! $commit =~ ^[0-9a-f]{40}$ ]]; then
        echo "Invalid PHP $PHP_VERSION commit in $asset" >&2
        return 1
      fi
    fi
    entries+=("${target%.tar.zst} $package_version${commit:+ $commit}")
  done
  if [ -z "$new_version" ]; then
    echo "No PHP $PHP_VERSION runtime package found for the version log" >&2
    return 1
  fi
  # Stable-build checks compare this log with upstream tag names.
  [[ "$new_version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] && new_version="php-$new_version"
  printf '%s\n' "$new_version" > "php$PHP_VERSION.log" || return 1
  # Preserve the other targets when only some platforms or variants are rebuilt.
  printf '%s\n' "${entries[@]}" "$previous" | awk 'NF && !seen[$1]++' > "php$PHP_VERSION.manifest" || return 1
  assets+=("./php$PHP_VERSION.log" "./php$PHP_VERSION.manifest")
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
  if [ "${#assets[@]}" -ne 0 ]; then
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
  fi
done
