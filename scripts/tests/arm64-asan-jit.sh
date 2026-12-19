#!/usr/bin/env bash
set -euo pipefail

# Check setup-php's ARM64 JIT setting as well as the two named modes.
export ASAN_OPTIONS=detect_leaks=0 UBSAN_OPTIONS=halt_on_error=1
export USE_ZEND_ALLOC=0 ZEND_DONT_UNLOAD_MODULES=1
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cat > "$work/jit.php" <<'PHP'
<?php
function increment(int $n): int { return 2 * $n + 1; }
$sum = 0;
for ($i = 0; $i < 10000; ++$i) {
    $sum += increment($i);
}
$jit = opcache_get_status(false)['jit'];
if (!$jit['enabled'] || !$jit['on'] || $sum !== 100000000) {
    exit(1);
}
printf("JIT OK %s %s %s\n", PHP_VERSION, PHP_ZTS ? 'ZTS' : 'NTS', ini_get('opcache.jit'));
PHP
for mode in 1235 tracing function; do
  options=(-n -d zend_extension=opcache -d opcache.enable=1 -d opcache.enable_cli=1
           -d opcache.jit_buffer_size=128M -d "opcache.jit=$mode")
  php-cgi "${options[@]}" -v
  php "${options[@]}" "$work/jit.php"
done
