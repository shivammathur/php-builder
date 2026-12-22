# Function package PHP SAPI build.
package_sapi() {
  sapi=$1
  (
    echo "::group::package_$sapi"
    zstd -V
    cd "${INSTALL_ROOT:?}"/.. || exit
    mv "$INSTALL_ROOT" "$INSTALL_ROOT-$sapi"
    arch="$(arch)"
    [[ "$arch" = "aarch64" || "$arch" = "arm64" ]] && ARCH_SUFFIX='_arm64' || ARCH_SUFFIX=''
    tar cf - "php$PHP_VERSION-$sapi" | zstd -22 -T0 --ultra > "php_$PHP_VERSION$PHP_PKG_SUFFIX-$sapi+$ID$VERSION_ID$ARCH_SUFFIX.tar.zst"
    echo "::endgroup::"
  )
}

# Function to package PHP
package_php() {
  (
    # shellcheck source=scripts/build_partials/revision.sh
    . "$(dirname "${BASH_SOURCE[0]}")/revision.sh"
    arch="$(arch)"
    [[ "$arch" = "aarch64" || "$arch" = "arm64" ]] && ARCH_SUFFIX='_arm64' || ARCH_SUFFIX=''
    # Keep debug symbols inline in ASAN builds for readable sanitizer stack traces.
    [ "${ASAN:-}" = "asan" ] || strip_debug
    stage_library_overlays
    echo "::group::package_php"
    cd "$INSTALL_ROOT" || exit
    local manifest="etc/php/$PHP_VERSION/.php-builder-manifest" release hash commit=
    local version_pattern='version="([0-9]+(\.[0-9]+){2}((-?[a-zA-Z]+([0-9]+)?)?){2})'
    [[ $(<"usr/bin/php-config$PHP_VERSION") =~ $version_pattern ]] || exit 1
    release=${BASH_REMATCH[1]}
    if [[ -f etc/php/$PHP_VERSION/COMMIT ]]; then
      commit=$(<"etc/php/$PHP_VERSION/COMMIT")
    fi
    release=$(build_version "$release" "$commit" "${PLANNED_BUILDS:-}")
    hash=$(sha256sum "usr/bin/php$PHP_VERSION") || exit 1
    echo "$release$PHP_PKG_SUFFIX${commit:+ $commit} ${hash%% *}" > "$manifest"
    echo "Creating Package using ZSTD"
    zstd -V
    tar -I 'zstd -22 -T0 --ultra' -cf "/tmp/php_$PHP_VERSION$PHP_PKG_SUFFIX+$ID$VERSION_ID$ARCH_SUFFIX.tar.zst" ./*

    if [ "${ASAN:-}" = "asan" ]; then
      echo "::endgroup::"
      exit 0
    fi

    copy_debug_symbols

    if [ -n "${SOURCE_DEBUG_ROOT:-}" ] && [ -d "$SOURCE_DEBUG_ROOT/usr/lib/debug/.build-id" ]; then
      source_debug_dir="$SOURCE_DEBUG_ROOT/usr/lib/debug/.build-id"
      target_debug_dir="$INSTALL_ROOT/usr/lib/debug/.build-id"
      find "$source_debug_dir" \( -type f -o -type l \) -print0 | while IFS= read -r -d '' source_debug_file; do
        relative_path="${source_debug_file#"$source_debug_dir"/}"
        target_debug_file="$target_debug_dir/$relative_path"
        if [ ! -e "$target_debug_file" ] && [ ! -L "$target_debug_file" ]; then
          mkdir -p "$(dirname "$target_debug_file")"
          cp -a "$source_debug_file" "$target_debug_file"
        fi
      done
    fi

    echo "$release$PHP_PKG_SUFFIX-dbgsym${commit:+ $commit} ${hash%% *}" > "$manifest"
    echo "Creating Debug Package using ZSTD"
    zstd -V
    tar -I 'zstd -22 -T0 --ultra' -cf "/tmp/php_$PHP_VERSION$PHP_PKG_SUFFIX-dbgsym+$ID$VERSION_ID$ARCH_SUFFIX.tar.zst" ./*

    echo "::endgroup::"
  )
}

# Function to package an intermediate build root.
package_root() {
  suffix=$1
  root_name=${2:-php$PHP_VERSION$suffix}
  (
    arch="$(arch)"
    [[ "$arch" = "aarch64" || "$arch" = "arm64" ]] && ARCH_SUFFIX='_arm64' || ARCH_SUFFIX=''
    echo "::group::package_$suffix"
    cd "$INSTALL_ROOT"/.. || exit
    zstd -V
    tar cf - "$root_name" | zstd -22 -T0 --ultra > "php_$PHP_VERSION$PHP_PKG_SUFFIX$suffix+$ID$VERSION_ID$ARCH_SUFFIX.tar.zst"
    mv "php_$PHP_VERSION$PHP_PKG_SUFFIX$suffix+$ID$VERSION_ID$ARCH_SUFFIX.tar.zst" /tmp
    echo "::endgroup::"
  )
}
