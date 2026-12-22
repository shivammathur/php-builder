#!/usr/bin/env bash

container_os_json_array=()
sapi_os_json_array=()
runner_os_json_array=()
test_container_os_json_array=()
test_runner_os_json_array=()
container_only='false'

# Store input container os versions in container_os_array,
# Store input runner os versions in runner_os_array,
# PHP SAPIs in sapi_array,
# and PHP versions to be built in php_array.
IFS=' ' read -r -a container_os_array <<<"${CONTAINER_OS_LIST:?}"
IFS=' ' read -r -a runner_os_array <<<"${RUNNER_OS_LIST:?}"
IFS=' ' read -r -a build_array <<<"${BUILD_LIST:?}"
IFS=' ' read -r -a sapi_array <<<"${SAPI_LIST:?}"
IFS=' ' read -r -a php_array <<<"$(bash scripts/check-php-version.sh "${PHP_LIST:?}" "${COMMIT:-'--build-new'}" "${PHP_SOURCE:-'--web-php'}")"

. scripts/build_partials/revision.sh

get_container_base() {
  [[ $1 = *arm64v8* ]] && echo "${CONTAINER_BASE_ARM:?}" || echo "${CONTAINER_BASE:?}"
}

get_dist_version() {
  [[ $1 = *arm64v8* ]] && echo "${os##*:}-arm" || echo "${os##*:}"
}

get_dist() {
  echo "${os%:*}" | cut -d'/' -f 2
}

is_asan_supported() {
  [ "${INCLUDE_ASAN:-true}" = true ] && [ "${1%%.*}" -ge 8 ]
}

# Use the same target names as the runtime archives and release manifest.
targets=()
declare -A planned=()
for php in "${php_array[@]}"; do
  [[ ${EXTENSIONS_CACHE_ONLY:-false} = true ]] && continue
  manifest=$(published_manifest "$php") || exit 1
  for os in "${container_os_array[@]}"; do
    platform=${os##*/}
    platform=${platform/:/}
    platform=${platform/debiantrixie/debian13}
    [[ $os != arm64v8/* ]] || platform+=_arm64
    for build in "${build_array[@]}"; do
      suffix=
      [[ $build != zts ]] || suffix=-zts
      targets+=("$php$suffix+$platform")
      if is_asan_supported "$php"; then targets+=("$php$suffix-asan+$platform"); fi
    done
  done
  planned[$php]=$(planned_builds "$manifest" "${targets[*]}") || exit 1
done

# Build a matrix array with container, distribution, distribution version and php-version and OS
for os in "${container_os_array[@]}"; do
  for php in "${php_array[@]}"; do
    for build in "${build_array[@]}"; do
      for asan in "" "asan"; do
        [ -n "$asan" ] && ! is_asan_supported "$php" && continue
        dist="$(get_dist "$os")"
        dist_version="$(get_dist_version "$os")"
        os_base="$(get_container_base "$os")"
        container_os_json_array+=("{\"container\": \"$os\", \"container-base\": \"$os_base\", \"php-version\": \"$php\", \"planned-builds\": \"${planned[$php]}\", \"dist\": \"$dist\", \"dist-version\": \"$dist_version\", \"build\": \"$build\", \"asan\": \"$asan\"}")
      done
    done
  done
done

# Build a matrix array with container, distribution, distribution version, php-version, build and SAPI.
for os in "${container_os_array[@]}"; do
  for php in "${php_array[@]}"; do
    for build in "${build_array[@]}"; do
      for asan in "" "asan"; do
        [ -n "$asan" ] && ! is_asan_supported "$php" && continue
        for sapi in "${sapi_array[@]}"; do
          dist="$(get_dist "$os")"
          dist_version="$(get_dist_version "$os")"
          os_base="$(get_container_base "$os")"
          sapi_os_json_array+=("{\"container\": \"$os\", \"container-base\": \"$os_base\", \"php-version\": \"$php\", \"dist\": \"$dist\", \"dist-version\": \"$dist_version\", \"build\": \"$build\", \"asan\": \"$asan\", \"sapi\": \"$sapi\"}")
        done
      done
    done
  done
done

# Build a matrix array with runner os, php-version and the build.
for os in "${runner_os_array[@]}"; do
  for php in "${php_array[@]}"; do
    for build in "${build_array[@]}"; do
      for asan in "" "asan"; do
        [ -n "$asan" ] && ! is_asan_supported "$php" && continue
        runner_os_json_array+=("{\"os\": \"$os\", \"php-version\": \"$php\", \"build\": \"$build\", \"asan\": \"$asan\"}")
      done
    done
  done
done

# Build a matrix array with runner os, php-version, build and the debug.
for os in "${container_os_array[@]}"; do
  for php in "${php_array[@]}"; do
    for build in "${build_array[@]}"; do
      for asan in "" "asan"; do
        [ -n "$asan" ] && ! is_asan_supported "$php" && continue
        for debug in debug release; do
          # ASAN builds ship unstripped as a single package.
          [ "$asan" = "asan" ] && [ "$debug" = "debug" ] && continue
          dist="$(get_dist "$os")"
          dist_version="$(get_dist_version "$os")"
          os_base="$(get_container_base "$os")"
          test_container_os_json_array+=("{\"container\": \"$os\", \"container-base\": \"$os_base\", \"php-version\": \"$php\", \"dist\": \"$dist\", \"dist-version\": \"$dist_version\", \"build\": \"$build\", \"asan\": \"$asan\", \"debug\": \"$debug\"}")
        done
      done
    done
  done
done

# Build a matrix array with runner os, php-version, build and the debug.
for os in "${runner_os_array[@]}"; do
  for php in "${php_array[@]}"; do
    for build in "${build_array[@]}"; do
      for asan in "" "asan"; do
        [ -n "$asan" ] && ! is_asan_supported "$php" && continue
        for debug in debug release; do
          # ASAN builds ship unstripped as a single package.
          [ "$asan" = "asan" ] && [ "$debug" = "debug" ] && continue
          test_runner_os_json_array+=("{\"os\": \"$os\", \"php-version\": \"$php\", \"build\": \"$build\", \"asan\": \"$asan\", \"debug\": \"$debug\"}")
        done
      done
    done
  done
done

for runner_os in "${runner_os_array[@]}"; do
  [[ "$runner_os" = *arm* ]] && runner_os="arm64v8/${runner_os/-arm/}"
  container_runner_os="${runner_os//-/:}"
  if [[ $CONTAINER_OS_LIST != *$container_runner_os* ]]; then
    container_only='true'
    break
  fi
done

# Output the matrices.
(
  # shellcheck disable=SC2001
  echo "container_os_matrix={\"include\":[$(echo "${container_os_json_array[@]}" | sed -e 's|} {|}, {|g')]}";
  # shellcheck disable=SC2001
  echo "sapi_os_matrix={\"include\":[$(echo "${sapi_os_json_array[@]}" | sed -e 's|} {|}, {|g')]}";
  # shellcheck disable=SC2001
  echo "runner_os_matrix={\"include\":[$(echo "${runner_os_json_array[@]}" | sed -e 's|} {|}, {|g')]}";
  # shellcheck disable=SC2001
  echo "test_container_os_matrix={\"include\":[$(echo "${test_container_os_json_array[@]}" | sed -e 's|} {|}, {|g')]}";
  # shellcheck disable=SC2001
  echo "test_runner_os_matrix={\"include\":[$(echo "${test_runner_os_json_array[@]}" | sed -e 's|} {|}, {|g')]}";
  echo "container_only=$container_only"
  echo "targets=${targets[*]}"
) >> "$GITHUB_OUTPUT"
