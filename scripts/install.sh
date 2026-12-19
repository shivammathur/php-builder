#!/usr/bin/env bash

# Phases overlap, so use total for elapsed time.
record_timing() {
  local phase=$1 start=$2 result=$3 elapsed
  elapsed=$(( (${EPOCHREALTIME/./} - start) / 1000 ))
  if [[ ${PHP_BUILDER_TIMINGS:-0} = 1 ]]; then
    printf 'php-builder\t%s\t%d ms\t%d\n' "$phase" "$elapsed" "$result" >&2
  elif [[ ${PHP_BUILDER_TIMINGS:-0} != 0 ]]; then
    printf 'php-builder\t%s\t%d ms\t%d\n' "$phase" "$elapsed" "$result" >> "$PHP_BUILDER_TIMINGS"
  fi
  return "$result"
}

timed() {
  local phase=$1 start=${EPOCHREALTIME/./} result=0
  shift
  "$@" || result=$?
  record_timing "$phase" "$start" "$result"
}

# Function to print usage help
print_help() {
  cat << HELP > /dev/stdout

Usage: ${0} [--remove] <php-version>

HELP
}

get() {
  mode=$1
  file_path=$2
  shift 2
  links=("$@")
  if [ "$mode" = "-s" ]; then
    sudo curl -sL "${links[0]}"
  else
    for link in "${links[@]}"; do
      status_code=$(sudo curl --connect-timeout 6 --retry 2 --retry-delay 1 -w "%{http_code}" -o "$file_path" -sL "$link") || status_code=000
      [ "$status_code" = "200" ] && break
    done
  fi
}

sudo_php_env() {
  if [ "${asan:-}" = "asan" ]; then
    sudo --preserve-env=UBSAN_OPTIONS,USE_ZEND_ALLOC env \
      ASAN_OPTIONS="${ASAN_OPTIONS:-detect_leaks=0}" \
      ZEND_DONT_UNLOAD_MODULES="${ZEND_DONT_UNLOAD_MODULES:-1}" \
      "$@"
  else
    sudo --preserve-env=ASAN_OPTIONS,UBSAN_OPTIONS,ZEND_DONT_UNLOAD_MODULES,USE_ZEND_ALLOC "$@"
  fi
}

set_base_version_id() {
  [[ "$ID" =~ ubuntu|debian ]] && return;
  if ! [ -d "$dist_info_dir" ]; then
    sudo mkdir -p "$dist_info_dir"
    get -q "$dist_info_dir"/os_releases.csv https://raw.githubusercontent.com/shivammathur/setup-php/develop/src/configs/os_releases.csv
  fi
  for base in ubuntu debian; do
    [[ "$ID_LIKE" =~ $base ]] && ID="$base" && VERSION_ID="$(grep -hr -m 1 "$VERSION_CODENAME" /usr/share/distro-info | cut -d ',' -f 1 | cut -d ' ' -f 1)" && break
  done
}

set_base_version_codename() {
  [[ "$ID" =~ ubuntu|debian ]] && return;
  if [[ "$ID_LIKE" =~ ubuntu ]]; then
    [[ -n "$UBUNTU_CODENAME" ]] && VERSION_CODENAME="$UBUNTU_CODENAME" && return;
    [ -e "$upstream_lsb" ] && VERSION_CODENAME=$(grep 'CODENAME' "$upstream_lsb" | cut -d '=' -f 2) && return;
    VERSION_CODENAME=$(grep -E -m1 'deb .*ubuntu.com' "$list_file" | cut -d ' ' -f 3) && VERSION_CODENAME=${VERSION_CODENAME%-*}
  elif [[ "$ID_LIKE" =~ debian ]] || command -v dpkg >/dev/null; then
    ID_LIKE=debian
    [[ -n "$DEBIAN_CODENAME" ]] && VERSION_CODENAME="$DEBIAN_CODENAME" && return;
    update_lists && VERSION_CODENAME=$(apt-cache show tzdata | grep -m 1 Provides | cut -d '-' -f 2)
  fi
}

set_base_version() {
  DIST_ID="$ID"
  if [ -e /tmp/os-release ]; then
    . /tmp/os-release
  else
    set_base_version_codename
    set_base_version_id
    printf "ID=%s\nVERSION_ID=%s\nVERSION_CODENAME=%s\n" "$ID" "$VERSION_ID" "$VERSION_CODENAME" | tee /tmp/os-release >/dev/null 2>&1
  fi
}

update_lists() {
  if [[ ${runner:-} = github && -s $list_file ]] && grep -Eq '^deb |^Types: *deb' "$list_file"; then
    # Skip unrelated third-party repositories without removing their cached indexes.
    timed apt-update ${SUDO:+"$SUDO"} apt-get update -o Dir::Etc::sourcelist="$list_file" -o Dir::Etc::sourceparts=- -o APT::Get::List-Cleanup=0 -o Acquire::Languages=none
  elif [[ ! -e /tmp/setup_php || ${1:-} = force ]]; then
    timed apt-update ${SUDO:+"$SUDO"} apt-get update && echo '' | tee /tmp/setup_php >/dev/null 2>&1 && lists_updated=true
  fi
}

fix_broken_packages() {
  sudo apt --fix-broken install >/dev/null 2>&1
}

install_packages() {
  local package architecture status native
  local -A installed=()
  packages=()
  native=$(dpkg --print-architecture) || return 1
  while IFS=$'\t' read -r package architecture status; do
    if [[ $status = [ih]'i ' && ( $architecture = "$native" || $architecture = all ) ]]; then
      installed[$package]=1
    fi
  done < <(dpkg-query -W -f='${Package}\t${Architecture}\t${db:Status-Abbrev}\n' -- "$@" 2>/dev/null)
  for package in "$@"; do
    [[ ${installed[$package]:-} ]] || packages+=("$package")
  done

  # A persistent runner may have both packages but still need an upgrade.
  if ! check_brotli_security >/dev/null 2>&1; then
    packages+=(libbrotli1 libbrotli-dev)
  fi
  (( ${#packages[@]} )) || return 0
  [[ ${lists_updated:-} = true ]] || update_lists force || return 1
  apt_mgr='apt-get'
  command -v apt-fast >/dev/null && apt_mgr='apt-fast'
  # Since apt 2.5.2, installing a package also upgrades the installed
  # packages built from the same source. For example, libmysqlclient21
  # upgrades mysql-server-8.0. Do not upgrade such unrelated packages.
  apt_install="sudo $debconf_fix $apt_mgr install -y --no-install-recommends"
  [[ $runner = local || ${runtime:-} = true ]] && apt_install+=" -o APT::Get::Upgrade-By-Source-Package=false"
  # shellcheck disable=SC2086 # apt_install includes the command and its arguments.
  timed apt-install $apt_install "${packages[@]}" || (timed apt-repair fix_broken_packages && timed apt-retry $apt_install "${packages[@]}")
}

add_prerequisites() {
  prerequisites=()
  command -v sudo >/dev/null && SUDO=sudo || prerequisites+=('sudo')
  command -v curl >/dev/null || prerequisites+=('curl')
  if [ "${#prerequisites[@]}" -gt 0 ]; then
    update_lists || return 1
    ${SUDO} apt-get install -y "${prerequisites[@]}" || return 1
    command -v sudo >/dev/null && SUDO=sudo
  fi
}

add_pear() {
  if ! [ -e /usr/bin/pear ]; then
    sudo curl -o /tmp/pear.phar -sL --retry 3 --retry-delay 1 --retry-all-errors https://raw.githubusercontent.com/pear/pearweb_phars/master/install-pear-nozlib.phar
    sudo_php_env php /tmp/pear.phar && sudo rm -f /tmp/pear.phar
    to_wait=()
    for script in pear pecl; do
      sudo_php_env "$script" channel-update "$script".php.net &
      to_wait+=("$!")
    done
    wait "${to_wait[@]}"
  fi
}

local_deps() {
  local deps libenchant_dev
  update_lists || return 1
  libenchant_dev=$(apt-cache show libenchant-?[0-9]+?-dev | grep 'Package' | head -n 1 | cut -d ' ' -f 2)
  deps=(apt-transport-https ca-certificates file gnupg jq zstd gcc g++ autoconf firebird-dev freetds-dev libacl1-dev libapparmor-dev libargon2-dev libaspell-dev libavif-dev libbrotli-dev libc-ares-dev libcurl4-openssl-dev libdb-dev libedit-dev "$libenchant_dev" libevent-dev libfreetype6-dev libheif-dev libraqm-dev libimagequant-dev libgearman-dev libgomp1 libgpgme-dev libicu-dev libjpeg-dev libkrb5-dev libldap-dev liblmdb-dev liblz4-dev libmagickwand-dev libmaxminddb-dev libmcrypt-dev libmemcached-dev libnghttp2-dev libonig-dev libpng-dev libpq-dev libqdbm-dev librabbitmq-dev librdkafka-dev librrd-dev libsmbclient-dev libsnmp-dev libsodium-dev libsqlite3-dev libssh2-1-dev libssl-dev libtidy-dev libtool libwebp-dev libwrap0-dev libxpm-dev libxml2-dev libxmlrpc-epi-dev libxslt1-dev libyaml-dev libzip-dev libzmq3-dev libzstd-dev make patch php-common shtool snmp systemd tzdata unixodbc-dev uuid-dev)
  install_packages "${deps[@]}"
}

# Keep this check self-contained: release users download only install.sh.
check_brotli_security() {
  local minimum package installed_version architecture
  case "$ID-$VERSION_ID" in
    ubuntu-22.04) minimum=1.0.9-2ubuntu0.1 ;;
    ubuntu-24.04) minimum=1.1.0-2ubuntu0.1 ;;
    ubuntu-26.04) minimum=1.2.0-3ubuntu0.1 ;;
    debian-12) minimum=1.0.9-2+deb12u1 ;;
    debian-13) minimum=1.1.0-2+deb13u1 ;;
    *) return 0 ;;
  esac
  architecture=$(dpkg --print-architecture) || return 1
  for package in libbrotli1 libbrotli-dev; do
    installed_version=$(dpkg-query -W -f='${db:Status-Abbrev}${Version}' "$package:$architecture") || return 1
    [[ $installed_version = [ih]'i '* ]] || return 1
    installed_version=${installed_version:3}
    if ! dpkg --compare-versions "$installed_version" ge "$minimum"; then
      printf 'Error: %s %s is vulnerable to CVE-2026-111497; enable %s-security and install >= %s.\n' \
        "$package" "$installed_version" "$VERSION_CODENAME" "$minimum" >&2
      return 1
    fi
  done
}

github_deps() {
  local deps
  deps=(libavif-dev libevent-dev libfreetype6-dev libgearman-dev libheif-dev libimagequant-dev libjpeg-dev libkrb5-dev libmcrypt-dev libpng-dev libraqm-dev librdkafka-dev librrd-dev libsmbclient-dev libssh2-1-dev libtiff-dev libwebp-dev libxpm-dev zlib1g-dev)
  [ "${asan:-}" != asan ] || deps+=(libmemcachedutil2)
  if [ "$VERSION_ID" = "22.04" ]; then
    deps+=('libxmlrpc-epi-dev')
    [[ "$arch" = "aarch64" || "$arch" = "arm64" ]] && deps+=('unixodbc-dev')
  elif [ "$VERSION_ID" = "24.04" ]; then
    deps+=('unixodbc-dev' 'libmagickcore-dev' 'libxmlrpc-epi-dev')
  elif [ "$VERSION_ID" = "26.04" ]; then
    deps+=('unixodbc-dev' 'libmagickcore-dev' 'libxmlrpc-epi-dev')
  fi
  install_packages "${deps[@]}"
}

# Direct setup-php installs can use runtime libraries instead of development headers.
setup_php_deps() {
  local deps suffix='' runtime=true
  deps=(libfreetype6 libheif1 libimagequant0 libkrb5-3 libmcrypt4 libodbc2 libodbcinst2 libraqm0 librdkafka1 libwebp7 libxpm4 uuid-dev zlib1g-dev)
  case "$ID-$VERSION_ID" in
    ubuntu-22.04) deps+=(libavif13 libtiff5 libsmbclient libjpeg-turbo8) ;;
    debian-12) deps+=(libavif15 libtiff6 libsmbclient libjpeg62-turbo) ;;
    ubuntu-24.04) deps+=(libjpeg-turbo8 libmagickcore-6.q16-7-extra); suffix=t64 ;;
    ubuntu-26.04) deps+=(libjpeg-turbo8 libmagickcore-7.q16-10-extra); suffix=t64 ;;
    debian-13) deps+=(libjpeg62-turbo libmagickcore-7.q16-10-extra); suffix=t64 ;;
  esac
  if [[ $suffix = t64 ]]; then
    deps+=(libavif16 libtiff6 libsmbclient0 libheif-plugin-aomdec libheif-plugin-aomenc libheif-plugin-libde265)
  elif [[ $runner = local ]]; then
    deps+=(libmagickcore-6.q16-6-extra)
  fi
  deps+=(libevent-2.1-7"$suffix" libgearman8"$suffix" libpng16-16"$suffix" librrd8"$suffix" libssh2-1"$suffix" libxmlrpc-epi0"$suffix")
  if [[ ${asan:-} = asan ]]; then
    deps+=(libmemcachedutil2"$suffix")
    [[ $version =~ ^8\.[67]$ ]] && deps+=(libncurses6)
  fi
  if [[ $runner = local ]]; then
    deps+=(ca-certificates file gnupg jq zstd gcc g++ autoconf libtool make patch php-common
           pkg-config shtool snmp systemd tzdata libargon2-1 libaspell15 libedit2 libenchant-2-2
           libfbclient2 libgomp1 liblmdb0 liblz4-1 libmaxminddb0 libnghttp2-14 libonig5 libpq5
           librabbitmq4 libsodium23 libsqlite3-0 libsybdb5 libxslt1.1 libyaml-0-2 libzmq5 libzstd1
           libcurl4"$suffix" libdb5.3"$suffix" libmemcached11"$suffix" libqdbm14"$suffix" libsnmp40"$suffix" libssl3"$suffix")
    case "$ID-$VERSION_ID" in
      ubuntu-22.04) deps+=(libicu70 libc-ares2 libldap-2.5-0 libmagickwand-6.q16-6 libzip4 libtidy5deb1 libgpgme11 libxml2) ;;
      debian-12)    deps+=(libicu72 libc-ares2 libldap-2.5-0 libmagickwand-6.q16-6 libzip4 libtidy5deb1 libgpgme11 libxml2) ;;
      ubuntu-24.04) deps+=(libicu74 libcares2 libldap2 libmagickwand-6.q16-7t64 libzip4t64 libtidy5deb1 libgpgme11t64 libxml2) ;;
      debian-13)    deps+=(libicu76 libcares2 libldap2 libmagickwand-7.q16-10 libzip5 libtidy58 libgpgme11t64 libxml2) ;;
      ubuntu-26.04) deps+=(libicu78 libcares2 libldap2 libmagickwand-7.q16-10 libzip5 libtidy58 libgpgme45 libxml2-16) ;;
    esac
  fi
  install_packages "${deps[@]}"
}

switch_version() {
  sudo update-alternatives --install /usr/lib/libphp"${version/%.*}".so libphp"${version/%.*}" /usr/lib/libphp"$version".so "${version/./}" && sudo ldconfig
  sudo update-alternatives --install /usr/lib/cgi-bin/php php-cgi-bin /usr/lib/cgi-bin/php"$version" "${version/./}"
  sudo update-alternatives --install /usr/sbin/php-fpm php-fpm /usr/sbin/php-fpm"$version" "${version/./}"
  sudo update-alternatives --set php-cgi-bin /usr/lib/cgi-bin/php"$version"
  sudo update-alternatives --set php-fpm /usr/sbin/php-fpm"$version"
  to_wait_arr=()
  for tool in phar phar.phar php-config phpize php php-cgi phpdbg; do
    (
      sudo update-alternatives --install /usr/bin/"$tool" "$tool" /usr/bin/"$tool$version" "${version/./}" \
                               --slave /usr/share/man/man1/"$tool".1 "$tool".1 /usr/share/man/man1/"$tool$version".1
      sudo update-alternatives --set "$tool" /usr/bin/"$tool$version"
    ) &
    to_wait_arr+=( $! )
  done
  wait "${to_wait_arr[@]}"
}

relocate_build() {
  build_dir=$1
  if [ -d "$build_dir"/lib ] && [ -h /lib ]; then
    sudo cp -rf "$build_dir"/lib/* "$build_dir"/usr/lib/
    sudo rm -rf "${build_dir:?}"/lib
  fi
  sudo cp -rf "$build_dir"/* /
}

extract_build() {
  tar_file=$1
  build_dir=$2
  if [[ "$DIST_ID" =~ ubuntu|debian ]]; then
    sudo tar -I zstd -xf "/tmp/$tar_file" -C / --no-same-owner
  else
    sudo tar -I zstd -xf "/tmp/$tar_file" -C "$build_dir" --no-same-owner
    relocate_build "$build_dir"
  fi
}

cleanup_apache_asan() {
  if [ -L /etc/apache2/php-asan-envvars ] &&
     { [ "$(readlink /etc/apache2/php-asan-envvars 2>/dev/null)" = "/etc/php/$version/apache2/asan-envvars" ] || [ ! -e /etc/apache2/php-asan-envvars ]; }; then
    sudo rm -f /etc/apache2/php-asan-envvars
    command -v a2disconf >/dev/null 2>&1 && sudo a2disconf php-asan-env >/dev/null 2>&1 || true
  fi
}

install() {
  to_wait=()
  DIST_ID="$ID"
  arch="$(arch)"
  [[ "$arch" = "aarch64" || "$arch" = "arm64" ]] && ARCH_SUFFIX='_arm64' || ARCH_SUFFIX=''
  if [ "$1" != "github" ]; then
    timed prerequisites add_prerequisites || return 1
    set_base_version
  fi
  if [[ -n ${setup_php:-} && ${PHP_BUILDER_DEPS:-runtime} = runtime &&
        ${INPUT_EXTENSIONS:-} != *-* && ! ${INPUT_TOOLS:-} =~ (phpize|php-config|pecl) &&
        $ID-$VERSION_ID =~ ^(ubuntu-(22|24|26)\.04|debian-1[23])$ ]]; then
    timed dependencies setup_php_deps &
    to_wait=("$!")
  elif [ "$1" != "github" ]; then
    timed dependencies local_deps &
    to_wait=("$!")
  else
    timed dependencies github_deps &
    to_wait=("$!")
  fi
  tar_file="php_$version$PHP_PKG_SUFFIX+$ID$VERSION_ID$ARCH_SUFFIX.tar.zst"
  timed download get -q "/tmp/$tar_file" "https://github.com/shivammathur/php-builder/releases/download/$version/$tar_file" || { wait "${to_wait[0]}"; return 1; }
  # Finish package installation before extracting patched library overlays.
  if [[ -n ${to_wait[*]// } ]]; then
    wait "$to_wait" || return 1
  fi
  timed brotli check_brotli_security || return 1
  sudo rm -rf /etc/php/"$version" /tmp/php"$version"
  [ "${asan:-}" = "asan" ] || cleanup_apache_asan
  sudo mkdir -m 777 -p /tmp/php"$version" /var/run /run/php /lib/systemd/system /usr/lib/tmpfiles.d /etc/apache2/mods-available /etc/apache2/conf-available /etc/apache2/sites-available /etc/nginx/sites-available /usr/lib/apache2/modules
  timed extract extract_build "$tar_file" /tmp/php"$version" || return 1
  . /etc/os-release
}

configure() {
  if [ "$runner" = "github" ]; then
    sudo rm -f "$pecl_file"
    pecl_file="/etc/php/$version/cli/conf.d/99-pecl.ini"
    sudo touch "$pecl_file"
    for sapi in $(php-config"$version" --php-sapis | sed -E -e 's/cli |handler//g'); do
      sudo ln -sf "$pecl_file" /etc/php/"$version"/"$sapi"/conf.d/99-pecl.ini
    done
  fi
  sudo chmod 777 "$pecl_file"
  for pear_scope in system user; do
    sudo_php_env pear config-set php_ini "$pecl_file" "$pear_scope"
  done
  echo '' | sudo tee /tmp/pecl_config >/dev/null 2>&1
  local fpm_start=${EPOCHREALTIME/./}
  local pidfile="/run/php/php$version-fpm.pid" attempt
  # The init script needs a PID file to restart published PHP 5.6 builds.
  if [[ $version = 5.6 ]]; then
    sudo sed -i "s|^;pid = .*|pid = $pidfile|" /etc/php/5.6/fpm/php-fpm.conf || return 1
  fi
  if [ -d /run/systemd/system ]; then
    # Enabling the unit also reloads the service manager.
    sudo systemctl enable php"$version"-fpm 2>/dev/null || sudo systemctl daemon-reload 2>/dev/null || true
  elif [[ -s $pidfile ]] && sudo start-stop-daemon --stop --quiet --signal QUIT \
      --pidfile "$pidfile" --name "php-fpm$version"; then
    # Avoid a 15-second init script timeout on unreaped FPM processes in containers.
    for ((attempt=0; attempt<20; attempt++)); do
      [[ -s $pidfile ]] || break
      sleep 0.05
    done
  fi
  sudo service php"$version"-fpm restart || true
  record_timing fpm "$fpm_start" "$?"
}

get_api_version_from_repo() {
  php_header="https://raw.githubusercontent.com/php/php-src/PHP-$version/main/php.h"
  status_code=$(curl -sSL -o /tmp/php.h -w "%{http_code}" "$php_header")
  if [ "$status_code" != "200" ]; then
    curl -sL "${php_header/PHP-$version/master}" | grep "PHP_API_VERSION" | cut -d' ' -f 3
  else
    grep "PHP_API_VERSION" /tmp/php.h | cut -d' ' -f 3
  fi
}

remove() {
  if ! [ -e /usr/bin/php"${version:?}" ]; then
    echo "Error: PHP $version is not installed"
    return 1;
  else
    phpapi="$(get_api_version_from_repo)"
  fi
  command -v sudo >/dev/null || (update_lists && apt-get install -y sudo)
  if [ -e /etc/init.d/php"$version"-fpm ]; then
    sudo service php"$version"-fpm stop || true
    if [ -d /run/systemd/system ]; then
      sudo systemctl disable php"$version"-fpm
      sudo systemctl daemon-reload
      sudo systemctl reset-failed
    fi
  fi
  [ -e /usr/lib/libphp"$version".so ] && sudo update-alternatives --remove libphp"${version/%.*}" /usr/lib/libphp"$version".so && sudo ldconfig
  [ -e /usr/lib/cgi-bin/php"$version" ] && sudo update-alternatives --remove php-cgi-bin /usr/lib/cgi-bin/php"$version"
  [ -e /usr/sbin/php-fpm"$version" ] && sudo update-alternatives --remove php-fpm /usr/sbin/php-fpm"$version"
  for tool in phar phar.phar php-config phpize php php-cgi phpdbg; do
    if [ -e /usr/bin/"$tool$version" ]; then
      sudo update-alternatives --remove "$tool" /usr/bin/"$tool$version"
      sudo rm -f /usr/bin/"$tool$version"
    fi
  done
  cleanup_apache_asan
  sudo find /etc /usr/share/man -name "php$version*" -delete
  sudo rm -rf /lib/systemd/system/php"$version"-fpm.service \
              /usr/lib/systemd/system/php"$version"-fpm.service \
              /etc/logrotate.d/php"$version"-fpm \
              /etc/php/"$version" \
              /usr/include/php/"$phpapi" \
              /usr/lib/libphp"$version".so \
              /usr/lib/apache2/modules/libphp"$version".so \
              /usr/lib/cgi-bin/php"$version" \
              /usr/lib/php/php"$version"-fpm-reopenlogs \
              /usr/lib/php/"$version" \
              /usr/lib/php/"${phpapi:?}"{,-asan,-zts-asan} \
              /usr/lib/tmpfiles.d/php"$version"-fpm.conf \
              /usr/lib/libphp"$version".so \
              /usr/sbin/php-fpm"$version" \
              /usr/share/php/"$version"
  return 0;
}

# avoid running without arguments
if [[ "${#}" -eq 0 ]]; then
  print_help
  exit 0;
fi

if [[ "$1" =~ remove ]]; then
  version=$2
  remove
  exit $?
elif [[ "$2" =~ remove ]]; then
  version=$1
  remove
  exit $?
fi

for arg in "$@"; do
  if [[ "$arg" =~ ^[0-9]+\.[0-9]+$ ]]; then
    version="$arg"
  elif [[ "$arg" =~ local|self-hosted ]]; then
    runner="local"
  elif [[ "$arg" =~ github ]]; then
    runner="github"
  elif [[ "$arg" =~ release|debug ]]; then
    debug="$arg"
  elif [[ "$arg" =~ nts|zts ]]; then
    build="$arg"
  elif [[ "$arg" =~ asan ]]; then
    asan="asan"
  fi
done

[[ -z "$version" ]] && version=8.1
[[ -z "$runner" ]] && runner=local
[[ -z "$debug" ]] && debug=release
[[ -z "$build" ]] && build=nts

if ! [[ $version =~ ^(5\.6|7\.[0-4]|8\.[0-7])$ ]]; then
  echo "Version $version is not supported";
  exit 1;
fi

if [ "${asan:-}" = "asan" ] && [ "${version%%.*}" -lt 8 ]; then
  echo "ASAN builds require PHP 8.0 or newer" >&2
  exit 1
fi

PHP_PKG_SUFFIX=
if [ "${build:?}" = "zts" ]; then
  PHP_PKG_SUFFIX="-zts"
fi
if [ "${asan:-}" = "asan" ]; then
  PHP_PKG_SUFFIX="$PHP_PKG_SUFFIX-asan"
fi
if [ "$debug" = "debug" ] && [ "${asan:-}" != "asan" ]; then
  PHP_PKG_SUFFIX="$PHP_PKG_SUFFIX-dbgsym"
fi
. /etc/os-release
pecl_file="/etc/php/$version/mods-available/pecl.ini"
debconf_fix='DEBIAN_FRONTEND=noninteractive'
list_dir='/etc/apt/sources.list.d'
list_file="$list_dir/$ID.sources"
[ -e "$list_file" ] || list_file='/etc/apt/sources.list'
upstream_lsb='/etc/upstream-release/lsb-release'
dist_info_dir='/usr/share/distro-info'
command -v sudo >/dev/null && SUDO=sudo || SUDO=
total_start=${EPOCHREALTIME/./}
trap 'record_timing total "$total_start" "$?"' EXIT
install "$runner" || exit 1
timed alternatives switch_version
timed pear add_pear
timed configure configure
