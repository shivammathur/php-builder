#!/usr/bin/env bash
set -euo pipefail

repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
# Load the real installer functions without running the command-line entry point.
printf 'ID=ubuntu\n' > "$work/os-release"
# shellcheck source=/dev/null
source <(sed -e '/^# avoid running without arguments/,$d' \
  -e "s|/etc/os-release|$work/os-release|g" "$repo/scripts/install.sh")

# Keep the install flow and extraction routing real, with no host writes/network.
sudo() { printf '%s\n' "$*" >> "$work/calls"; }
get() { return "${fetch_result:-0}"; }
add_prerequisites() { :; }
github_deps() { echo github >> "$work/calls"; }
local_deps() { echo local >> "$work/calls"; }
setup_php_deps() { echo runtime >> "$work/calls"; return "${deps_result:-0}"; }
check_brotli_security() { return "${check_result:-0}"; }
set_base_version() { DIST_ID="$ID"; ID=ubuntu; VERSION_ID=22.04; }
relocate_build() { printf 'relocate %s\n' "$1" >> "$work/calls"; }

version=7.0
PHP_PKG_SUFFIX=-zts-dbgsym
unset setup_php PHP_BUILDER_DEPS INPUT_EXTENSIONS INPUT_TOOLS
for mode in github local; do
  for distro in ubuntu debian linuxmint; do
    : > "$work/calls"
    ID=$distro VERSION_ID=22.04
    unset DIST_ID
    install "$mode"
    grep -qx "$mode" "$work/calls"
    if [[ $distro = ubuntu || $distro = debian ]]; then
      grep -q ' -C / --no-same-owner$' "$work/calls"
      if grep -q '^relocate ' "$work/calls"; then exit 1; fi
    else
      grep -q ' -C /tmp/php7.0 --no-same-owner$' "$work/calls"
      grep -q '^relocate /tmp/php7.0$' "$work/calls"
    fi
  done
done

# The direct setup-php path uses runtime libraries unless builds need headers.
setup_php=https://setup-php.com
for mode in github local; do
  : > "$work/calls"
  install "$mode"
  grep -qx runtime "$work/calls"
  : > "$work/calls"
  PHP_BUILDER_DEPS=full install "$mode"
  INPUT_EXTENSIONS='redis-6.2.0' install "$mode"
  INPUT_TOOLS=phpize install "$mode"
  [[ $(grep -cx "$mode" "$work/calls") = 3 ]]
done

# Neither parallel failure nor a failed minimum-version check may replace PHP.
: > "$work/calls"
if fetch_result=1 install github; then exit 1; fi
if deps_result=1 install github; then exit 1; fi
if check_result=1 install github; then exit 1; fi
[[ $(grep -cx runtime "$work/calls") = 3 ]]
if grep -Eq '^(rm|tar) ' "$work/calls"; then exit 1; fi
echo 'Installer platform, dependency selection and failure checks passed'
