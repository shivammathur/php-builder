#!/usr/bin/env bash
set -euo pipefail

repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin"

# Exercise the release entry point without network access or publication.
cat > "$work/bin/gh" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$RELEASE_CALLS"
case "$*" in
  'release list --limit 100 --json tagName '*) echo "${existing_series:-}" ;;
  'api --paginate '*)
    for series in 8.7 8.5 5.6; do
      printf '%s\tinstall.sh\n' "$series"
      [[ ! -f php$series.manifest ]] || awk -v v="$series" '{print v "\tphp_" $1 ".tar.zst"}' "php$series.manifest"
    done ;;
  'release upload '*'.tar.zst'*)
    [[ ${fail_package:-} != true ]] || exit 1 ;;
  'release download '*'-p build.log') printf 'previous build\n' > build.log ;;
  'release download '*'.manifest -O -') [[ -s previous.manifest ]] && cat previous.manifest ;;
  'release download '*) cp php"$3".* "${!#}/" ;;
  'release upload '*'/install.sh --clobber')
    [[ $3 != "${fail_upload:-}" ]] || exit 1
    cp "$4" "installer-$3.sh" ;;
esac
SH
cat > "$work/bin/curl" <<'SH'
#!/usr/bin/env bash
echo 'Version logging must not query upstream' >&2
exit 1
SH
cat > "$work/bin/sudo" <<'SH'
#!/usr/bin/env bash
exec "$@"
SH
chmod +x "$work/bin/"*
export PATH="$work/bin:$PATH"
export GITHUB_MESSAGE='' PHP_SOURCE=--web-php

start_case() {
  mkdir -p "$work/$1/builds/packages" "$work/$1/scripts"
  cd "$work/$1"
  cp "$repo/scripts/retry.sh" "$repo/scripts/install.sh" scripts/
  export PHP_LIST=$2 RELEASE_CALLS="$PWD/release-calls"
  : > "$RELEASE_CALLS"
}

package() {
  local archive=$1 version=$2 variant hash commit=
  mkdir -p root/usr/include/php/20260924/main "root/etc/php/$PHP_LIST"
  variant=${archive#php_"$PHP_LIST"}
  mkdir -p root/usr/bin
  echo "$version" > "root/usr/bin/php$PHP_LIST"
  hash=$(sha256sum "root/usr/bin/php$PHP_LIST")
  if [[ $version = *-dev && ${3:-} != missing ]]; then
    commit=${3:-0123456789abcdef0123456789abcdef01234567}
    echo "$commit" > "root/etc/php/$PHP_LIST/COMMIT"
  fi
  echo "${revision:-$version}${variant%%+*}${commit:+ $commit} ${hash%% *}" > "root/etc/php/$PHP_LIST/.php-builder-manifest"
  printf '#define PHP_VERSION "%s"\n' "$version" > root/usr/include/php/20260924/main/php_version.h
  tar -I zstd -cf "builds/packages/$archive" -C root ./usr ./etc
}

expect_log() {
  bash "$repo/scripts/release.sh" > output 2>&1 || { cat output; exit 1; }
  [ "$(cat "php$PHP_LIST.log")" = "$1" ]
  grep -q '^release upload ' "$RELEASE_CALLS"
}

expect_failure() {
  : > "$RELEASE_CALLS"
  printf 'previous version\n' > "php$PHP_LIST.log"
  if bash "$repo/scripts/release.sh" > output 2>&1; then
    echo "Release unexpectedly succeeded in $PWD" >&2
    exit 1
  fi
  [ "$(cat "php$PHP_LIST.log")" = 'previous version' ]
  if grep -Eq '^release (upload|create) ' "$RELEASE_CALLS"; then exit 1; fi
}

start_case stable-ga 8.6
package php_8.6+ubuntu24.04.tar.zst 8.6.0
package php_8.6-zts+ubuntu24.04_arm64.tar.zst 8.6.0
package php_8.6-asan+ubuntu24.04.tar.zst 8.6.0
package php_8.6-zts-asan+ubuntu24.04_arm64.tar.zst 8.6.0
# Debug symbols and extension caches must not be treated as runtime packages.
package php_8.6-dbgsym+ubuntu24.04.tar.zst 8.6.0
touch builds/packages/php_8.6-extensions-cache+ubuntu24.04.tar.zst
touch builds/packages/php_8.6-asan-extensions-cache+ubuntu24.04.tar.zst
# Older workflow artifacts can contain both formats.
touch builds/packages/php_8.6+ubuntu24.04.tar.xz
expect_log php-8.6.0
grep -Fxq '8.6-zts-asan+ubuntu24.04_arm64 8.6.0' php8.6.manifest
[[ $(wc -l < php8.6.manifest) -eq 4 ]]
if grep -Fq '.tar.xz' "$RELEASE_CALLS"; then exit 1; fi

start_case stable 8.5
package php_8.5+ubuntu22.04.tar.zst 8.5.13
expect_log php-8.5.13

# Inspect the actual runtime archives before and after adding debug symbols.
(
  # shellcheck source=scripts/build_partials/package.sh
  source "$repo/scripts/build_partials/package.sh"
  strip_debug() { :; }
  stage_library_overlays() { :; }
  copy_debug_symbols() { :; }
  arch() { echo x86_64; }
  tar() { command tar -I zstd -cf "$work/${4##*/}" "${@:5}"; }
  INSTALL_ROOT="$PWD/root" PHP_VERSION=8.5 PHP_PKG_SUFFIX=-zts ID=ubuntu VERSION_ID=22.04
  mkdir -p root/usr/bin
  printf 'version="8.5.13-1+deb13"\n' > root/usr/bin/php-config8.5
  hash=$(sha256sum root/usr/bin/php8.5)
  package_php >/dev/null
  for suffix in -zts -zts-dbgsym; do
    target="8.5$suffix+ubuntu22.04"
    [[ $(command tar -I zstd -xOf "$work/php_$target.tar.zst" ./etc/php/8.5/.php-builder-manifest) = "8.5.13$suffix ${hash%% *}" ]]
  done
)

start_case legacy 5.6
package php_5.6+ubuntu22.04.tar.zst 5.6.40
expect_log php-5.6.40

# The upstream tag stays unchanged while package revisions advance.
start_case revisions 8.2
(
  # shellcheck source=scripts/build_partials/revision.sh
  source "$repo/scripts/build_partials/revision.sh"
  # shellcheck source=scripts/build_partials/package.sh
  source "$repo/scripts/build_partials/package.sh"
  strip_debug() { :; }
  stage_library_overlays() { :; }
  copy_debug_symbols() { :; }
  arch() { echo x86_64; }
  tar() { command tar -I zstd -cf "$work/revisions/builds/packages/${4##*/}" "${@:5}"; }
  INSTALL_ROOT="$PWD/root" PHP_VERSION=8.2 PHP_PKG_SUFFIX=-zts ID=ubuntu VERSION_ID=24.04
  mkdir -p root/usr/bin root/etc/php/8.2 root/usr/include/php/20220829/main
  echo '8.2-zts+ubuntu24.04 8.2.37' > previous.manifest
  for expected in 8.2.38 8.2.38-1 8.2.38-2 8.2.39; do
    patch=${expected%-*}
    PLANNED_BUILDS=$(planned_builds "$(<previous.manifest)" "8.2-zts+ubuntu24.04")
    echo "$patch" > root/usr/bin/php8.2
    hash=$(sha256sum root/usr/bin/php8.2)
    echo "version=\"$patch\"" > root/usr/bin/php-config8.2
    echo "#define PHP_VERSION \"$patch\"" > root/usr/include/php/20220829/main/php_version.h
    package_php >/dev/null
    expect_log "php-$patch"
    grep -Fxq "8.2-zts+ubuntu24.04 $expected" php8.2.manifest
    [[ $(command tar -I zstd -xOf builds/packages/php_8.2-zts-dbgsym+ubuntu24.04.tar.zst ./etc/php/8.2/.php-builder-manifest) = "$expected-zts-dbgsym ${hash%% *}" ]]
    cp php8.2.manifest previous.manifest
    expect_failure
  done
  previous=$'8.2+debian13 8.2.38-10\n8.2-asan+debian13 8.2.38-9'
  [[ $(planned_builds "$previous" "8.2+debian13 8.2-asan+debian13") = 8.2.38-11 ]]
  [[ $(planned_builds "$previous" "8.2+debian13") = 8.2.38-10 ]]
)

start_case partial 8.2
printf '8.2+ubuntu24.04 8.2.37-3\n8.2+debian13 8.2.38-2\n' > previous.manifest
revision=8.2.37-3 package php_8.2+ubuntu24.04.tar.zst 8.2.37
expect_log php-8.2.38
diff <(sort previous.manifest) php8.2.manifest
PHP_TARGETS="8.2+ubuntu24.04 8.2+debian13" expect_failure
PHP_TARGETS="8.2+ubuntu24.04" expect_failure
revision=8.2.37-3 package php_8.2-dbgsym+ubuntu24.04.tar.zst 8.2.37
PHP_TARGETS="8.2+ubuntu24.04" expect_log php-8.2.38
sed -i 's/^sleep=.*/sleep=0/' scripts/retry.sh
: > "$RELEASE_CALLS"
if fail_package=true bash "$repo/scripts/release.sh" >output 2>&1; then exit 1; fi
if grep -Eq '^release upload .*php8.2.(log|manifest)' "$RELEASE_CALLS"; then exit 1; fi

start_case same-commit 8.7
sha=0123456789abcdef0123456789abcdef01234567
echo "8.7+ubuntu24.04 8.7.0-dev $sha" > previous.manifest
package php_8.7+ubuntu24.04.tar.zst 8.7.0-dev
expect_failure
revision=8.7.0-dev-1 package php_8.7+ubuntu24.04.tar.zst 8.7.0-dev
expect_log 8.7.0-dev
grep -Fxq "8.7+ubuntu24.04 8.7.0-dev-1 $sha" php8.7.manifest
cp php8.7.manifest previous.manifest
echo "8.7-asan+debian12 8.7.0-dev $sha" >> previous.manifest
expect_log 8.7.0-dev
grep -Fxq "8.7+ubuntu24.04 8.7.0-dev-1 $sha" php8.7.manifest

start_case unavailable-manifest 8.2
package php_8.2+ubuntu24.04.tar.zst 8.2.38
existing_series=8.2 expect_failure

start_case prerelease 8.6
package php_8.6-zts+ubuntu24.04.tar.zst 8.6.0RC2-dev
expect_log 8.6.0RC2-dev

start_case master 8.7
cat > previous.manifest <<'EOF'
8.7+ubuntu24.04 8.7.0-dev bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
8.7-asan+ubuntu22.04 8.7.0-dev cccccccccccccccccccccccccccccccccccccccc
EOF
package php_8.7+ubuntu24.04.tar.zst 8.7.0-dev
package php_8.7-zts-asan+ubuntu26.04_arm64.tar.zst 8.7.0-dev aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
expect_log 8.7.0-dev
grep -q 'php8.7.manifest' "$RELEASE_CALLS"
grep -Fxq '8.7+ubuntu24.04 8.7.0-dev 0123456789abcdef0123456789abcdef01234567' php8.7.manifest
grep -Fxq '8.7-zts-asan+ubuntu26.04_arm64 8.7.0-dev aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa' php8.7.manifest
grep -Fxq '8.7-asan+ubuntu22.04 8.7.0-dev cccccccccccccccccccccccccccccccccccccccc' php8.7.manifest
[[ $(wc -l < php8.7.manifest) -eq 3 ]]

# Stable and nightly builds publish identical installers to every release.
cp ../stable/php8.5.log ../legacy/php5.6.log ../legacy/php5.6.manifest .
: > "$RELEASE_CALLS"
if PHP_LIST=8.5 bash "$repo/scripts/publish-installer.sh" >output 2>&1; then exit 1; fi
if grep -q '^release upload ' "$RELEASE_CALLS"; then exit 1; fi
cp ../stable/php8.5.manifest .
PHP_LIST=8.5 bash "$repo/scripts/publish-installer.sh"
[[ $(grep -c '^release upload ' "$RELEASE_CALLS") = 3 ]]
cmp installer-5.6.sh installer-8.7.sh
cmp installer-8.5.sh installer-8.7.sh
grep -Fxq '  [8.5]=8.5.13' installer-8.7.sh
grep -Fxq '  [8.7+ubuntu24.04]="8.7.0-dev 0123456789abcdef0123456789abcdef01234567"' installer-8.7.sh
grep -Fxq '  [8.7-zts-asan+ubuntu26.04_arm64]="8.7.0-dev aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"' installer-8.7.sh
grep -q '@PHP_VERSIONS@' scripts/install.sh
if grep -q '@PHP_VERSIONS@' installer-8.7.sh; then exit 1; fi
: > "$RELEASE_CALLS"
echo 'php-8.5.12' > php8.5.log
if bash "$repo/scripts/publish-installer.sh" >output 2>&1; then exit 1; fi
if grep -q '^release upload ' "$RELEASE_CALLS"; then exit 1; fi
cp ../stable/php8.5.log .
bash "$repo/scripts/publish-installer.sh"
[[ $(grep -c '^  \[8\.5' installer-8.7.sh) = 1 ]]
grep -Fxq '  [8.5]=8.5.13' installer-8.7.sh
[[ $(grep -c '^release upload ' "$RELEASE_CALLS") = 3 ]]
cmp installer-5.6.sh installer-8.7.sh
cmp installer-8.5.sh installer-8.7.sh

# A complete nightly build only needs one version and commit.
sed -i 's/ [a-f0-9]\{40\}$/ 0123456789abcdef0123456789abcdef01234567/' php8.7.manifest
bash "$repo/scripts/publish-installer.sh"
[[ $(grep -c '^  \[8\.7' installer-8.7.sh) = 1 ]]
grep -Fxq '  [8.7]="8.7.0-dev 0123456789abcdef0123456789abcdef01234567"' installer-8.7.sh
cmp installer-5.6.sh installer-8.7.sh
cmp installer-8.5.sh installer-8.7.sh

# Never publish without the triggering release, or report success after a failed upload.
: > "$RELEASE_CALLS"
if PHP_LIST=8.6 bash "$repo/scripts/publish-installer.sh" >output 2>&1; then exit 1; fi
if grep -q '^release upload ' "$RELEASE_CALLS"; then exit 1; fi
sed -i 's/^sleep=.*/sleep=0/' scripts/retry.sh
rm installer-*.sh
if fail_upload=8.5 bash "$repo/scripts/publish-installer.sh" >output 2>&1; then exit 1; fi
[[ $(grep -c '^release upload 8.5 ' "$RELEASE_CALLS") = 5 ]]
[[ ! -e installer-8.5.sh ]]
cmp installer-5.6.sh installer-8.7.sh

# Mixed stable builds must keep their individual revisions.
sed -i 's/8\.5\.13$/8.5.13-1/' php8.5.manifest
bash "$repo/scripts/publish-installer.sh"
grep -Fxq '  [8.5]=8.5.13-1' installer-8.7.sh
echo '8.5-zts+debian13 8.5.12' >> php8.5.manifest
bash "$repo/scripts/publish-installer.sh"
grep -Fxq '  [8.5+ubuntu22.04]="8.5.13-1"' installer-8.7.sh
grep -Fxq '  [8.5-zts+debian13]="8.5.12"' installer-8.7.sh
[[ $(grep -c '^  \[8\.5' installer-8.7.sh) = 2 ]]

# Never interpolate malformed release metadata into the installer.
for file in php8.5.log php8.7.manifest; do
  : > "$RELEASE_CALLS"
  cp "$file" backup
  echo 'unexpected input' >> "$file"
  if bash "$repo/scripts/publish-installer.sh" >output 2>&1; then exit 1; fi
  if grep -q '^release upload ' "$RELEASE_CALLS"; then exit 1; fi
  mv backup "$file"
done

for bad_commit in missing invalid; do
  start_case "$bad_commit-commit" 8.7
  package php_8.7+ubuntu24.04.tar.zst 8.7.0-dev "$bad_commit"
  expect_failure
done

start_case wrong-binary 8.6
package php_8.6+ubuntu24.04.tar.zst 8.6.1
echo changed >> root/usr/bin/php8.6
tar -I zstd -cf builds/packages/php_8.6+ubuntu24.04.tar.zst -C root ./usr ./etc
expect_failure

start_case downgrade 8.6
echo '8.6+ubuntu24.04 8.6.2' > previous.manifest
package php_8.6+ubuntu24.04.tar.zst 8.6.1
expect_failure

start_case mixed-versions 8.6
package php_8.6+ubuntu24.04.tar.zst 8.6.0-dev
package php_8.6-zts+ubuntu24.04.tar.zst 8.6.1-dev
expect_failure

start_case mixed-asan-versions 8.6
package php_8.6+ubuntu24.04.tar.zst 8.6.0-dev
package php_8.6-asan+ubuntu24.04.tar.zst 8.6.1-dev
expect_failure

start_case wrong-series 8.6
package php_8.6+ubuntu24.04.tar.zst 8.7.0-dev
expect_failure

start_case invalid-version 8.6
package php_8.6+ubuntu24.04.tar.zst invalid
expect_failure

start_case missing-header 8.6
mkdir empty
tar -I zstd -cf builds/packages/php_8.6+ubuntu24.04.tar.zst -C empty .
expect_failure

start_case corrupt-archive 8.6
printf 'invalid archive\n' > builds/packages/php_8.6+ubuntu24.04.tar.zst
expect_failure

start_case no-runtime 8.6
touch builds/packages/php_8.6-dbgsym+ubuntu24.04.tar.zst
expect_failure

start_case cache-only 8.6
touch builds/packages/php_8.6-extensions-cache+ubuntu24.04.tar.zst
touch builds/packages/php_8.6-asan-extensions-cache+ubuntu24.04.tar.zst
EXTENSIONS_CACHE_ONLY=true bash "$repo/scripts/release.sh" > output 2>&1
[ ! -f php8.6.log ]
[ ! -f php8.6.manifest ]
grep -q '^release upload ' "$RELEASE_CALLS"

echo 'Release version and installer checks passed'
