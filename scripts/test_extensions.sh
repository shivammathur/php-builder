set -e
php -m

extensions=()  
while read -r extension_config; do
  extensions+=($(echo "$extension_config" | cut -d ' ' -f 2 | cut -d '-' -f 1))
done < config/extensions/"$PHP_VERSION"

ext_dir="$(php-config --extension-dir)"

. scripts/extension-source.sh
[[ "$ext_dir" != *-asan ]] || ASAN=asan

if [[ ${ASAN:-} = asan && $PHP_VERSION =~ ^8\.[1-3]$ && $(dpkg --print-architecture) = arm64 ]]; then
  bash scripts/tests/arm64-asan-jit.sh
fi

for extension in "${extensions[@]}"; do
  asan_excludes_extension "$extension" && continue
  if [ "${ASAN:-}" = asan ] || grep -qx "$extension" config/optional-extensions; then
    test -f "$ext_dir/$extension.so"
    if [ "${ASAN:-}" = asan ] && compgen -G "/etc/php/$PHP_VERSION/*/conf.d/*-$extension.ini" >/dev/null; then
      echo "$extension is enabled by default in the ASAN package" >&2
      exit 1
    fi
    continue
  fi

  if [ "$extension" = "pcov" ]; then
    ln -sf /etc/php/"$PHP_VERSION"/mods-available/pcov.ini /etc/php/"$PHP_VERSION"/cli/conf.d/20-pcov.ini
  fi
  php -r "if(! extension_loaded(\"$extension\")) {throw new Exception(\"$extension not found\");}"
done
