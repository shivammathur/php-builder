#!/usr/bin/env bash
set -euo pipefail

repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
# shellcheck source=/dev/null
source <(sed -e '/^# avoid running without arguments/,$d' \
  -e "s|/tmp/pecl_config|$work/pecl_config|g" -e "s|/tmp/setup_php|$work/setup_php|g" \
  -e "s|/etc/php/5.6/fpm/|$work/|g" \
  -e "s|/run/php/|$work/|g" -e "s|/run/systemd/system|$work/systemd|g" "$repo/scripts/install.sh")

# Model a runner with held packages, a foreign architecture and a partial install.
ID=ubuntu VERSION_ID=24.04 VERSION_CODENAME=noble
runner=github SUDO=sudo debconf_fix=DEBIAN_FRONTEND=noninteractive
list_file=$work/ubuntu.sources
printf 'Types: deb\n' > "$list_file"
dpkg() {
  if [[ $1 = --print-architecture ]]; then
    echo "${test_arch:-amd64}"
  else
    [[ $1 = --compare-versions && $2 = "$expected" && $3 = ge && $4 = "$2" ]]
  fi
}
dpkg-query() {
  case "${!#}" in
    libbrotli1:"${test_arch:-amd64}") printf 'ii %s' "$expected" ;;
    libbrotli-dev:"${test_arch:-amd64}") printf '%s' "${brotli_dev-ii $expected}" ;;
    *) printf 'foo\tamd64\tii \nbar\tall\thi \nbaz\tarm64\tii \nqux\tamd64\tiU \n' ;;
  esac
}
sudo() {
  printf '%s\n' "$*" >> "$work/calls"
  if [[ $1 = tee ]]; then tee "$2"; fi
  if [[ $1 = apt-get && $2 = update ]]; then return "${update_result:-0}"; fi
  if [[ $1 = start-stop-daemon ]]; then rm "$work/php8.5-fpm.pid"; fi
  if [[ $1 = sed && $2 = -i ]]; then sed -i.bak "${@:3}"; fi
  return 0
}

expected=1.1.0-2ubuntu0.1
install_packages foo bar
[[ ! -e $work/calls ]]
install_packages foo bar baz qux missing
grep -q "^apt-get update .*Dir::Etc::sourcelist=$list_file " "$work/calls"
grep -q 'install -y --no-install-recommends baz qux missing$' "$work/calls"
[[ $(wc -l < "$work/calls") -eq 2 ]]

# Even a pre-populated runner must refresh and verify both native Brotli packages.
runner=local
touch "$work/setup_php"
for brotli_dev in '' 'rc 1.1.0-2ubuntu0.1' 'ii 1.1.0-2'; do
  : > "$work/calls"
  unset lists_updated
  if check_brotli_security 2>/dev/null; then exit 1; fi
  install_packages foo
  grep -qx 'apt-get update' "$work/calls"
  grep -q 'Upgrade-By-Source-Package=false libbrotli1 libbrotli-dev$' "$work/calls"
  [[ $(wc -l < "$work/calls") -eq 2 ]]
done
: > "$work/calls"
unset lists_updated
if update_result=1 install_packages foo; then exit 1; fi
[[ $(wc -l < "$work/calls") -eq 1 ]]

# Cached extensions and later phpize builds need the libraries and headers
# even when no tools or extensions were requested from setup-php.
for runner in local github; do
  : > "$work/calls"
  ID=ubuntu VERSION_ID=24.04 version=8.5 asan=asan setup_php_deps
  for package in libevent-dev libssl-dev librdkafka-dev libssh2-1-dev libgearman-dev librrd-dev libsmbclient-dev; do
    grep -qw "$package" "$work/calls"
  done
  if [[ $runner = local ]]; then
    for package in libenchant-2-dev libmagickwand-dev libmemcached-dev libpq-dev libyaml-dev; do
      grep -qw "$package" "$work/calls"
    done
  else
    grep -qw libmemcachedutil2t64 "$work/calls"
  fi
done

# Check the runtime dependencies of readline.so on lean runner images.
for distro in debian-12 debian-13 ubuntu-22.04 ubuntu-24.04 ubuntu-26.04; do
  for version in 8.5 8.6 8.7; do
    for asan in '' asan; do
      : > "$work/calls"
      ID=${distro%-*} VERSION_ID=${distro#*-} runner=local setup_php_deps
      if [[ $asan = asan && $version != 8.5 ]]; then
        grep -qw libncurses6 "$work/calls"
      elif grep -qw libncurses6 "$work/calls"; then
        exit 1
      fi
    done
  done
done

# Legacy builds need an active PID file on the initial install and on switches.
runner=local pecl_file=$work/pecl.ini version=5.6
echo ';pid = /var/run/php/php5.6-fpm.pid' > "$work/php-fpm.conf"
configure
[[ -f $work/pecl_config ]]
configure
[[ $(cat "$work/php-fpm.conf") = "pid = $work/php5.6-fpm.pid" ]]

# A running SysV master should exit before restart. Systemd owns its own stop.
version=8.5
: > "$work/calls"
echo 123 > "$work/php8.5-fpm.pid"
configure
grep -qx "start-stop-daemon --stop --quiet --signal QUIT --pidfile $work/php8.5-fpm.pid --name php-fpm8.5" "$work/calls"
[[ $(tail -1 "$work/calls") = 'service php8.5-fpm restart' ]]
mkdir "$work/systemd"
: > "$work/calls"
echo 123 > "$work/php8.5-fpm.pid"
configure
[[ $(tail -2 "$work/calls") = $'systemctl enable php8.5-fpm\nservice php8.5-fpm restart' ]]

echo 'Installer dependency and FPM checks passed'
