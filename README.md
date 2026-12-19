# PHP Builder

<a href="https://github.com/shivammathur/php-builder" title="PHP Builder"><img alt="Build status" src="https://github.com/shivammathur/php-builder/workflows/Build%20PHP/badge.svg"></a>
<a href="https://github.com/shivammathur/php-builder/blob/main/LICENSE" title="license"><img alt="LICENSE" src="https://img.shields.io/badge/license-MIT-428f7e.svg"></a>
<a href="https://github.com/shivammathur/php-builder/tree/main/builds" title="builds"><img alt="PHP Versions Supported" src="https://img.shields.io/badge/php-5.6 to 8.7-8892BF.svg"></a>

- This projects builds PHP 5.6 and above (including a nightly build from the master branch of PHP) on `Ubuntu` and `Debian`.
- To install PHP, follow the instructions in the [install](#install) section.
- To download a PHP build, refer to the [builds](#Builds) section.

## Contents

- [OS Support](#os-support)
- [Install](#install)
- [Extensions](#extensions)
- [JIT](#jit)
- [ASAN](#asan-addresssanitizer)
- [SAPI Support](#sapi-support)
- [Builds](#builds)
- [Uninstall](#uninstall)
- [Related Projects](#related-projects)
- [License](#license)
- [Dependencies](#dependencies)

## OS Support

- Ubuntu 22.04 (Jammy) amd64/arm64
- Ubuntu 24.04 (Noble) amd64/arm64
- Ubuntu 26.04 (Resolute) amd64/arm64
- Debian 12 (Bookworm) amd64/arm64
- Debian 13 (Trixie) amd64/arm64

All other distributions based on the above operating systems will also be supported on best effort basis.

## Install

- Fetch the installer:

```bash
curl -sSLO https://github.com/shivammathur/php-builder/releases/latest/download/install.sh
chmod a+x ./install.sh
```

The installer takes the following options:
```bash
./install.sh <php-version> [release|debug] [nts|zts] [asan]
```

The `php-version` is required, and `release` and `nts` are the defaults.

- release: No debugging symbols
- debug: With debugging symbols
- nts: Non Thread Safe
- zts: Thread Safe
- asan: AddressSanitizer build (PHP 8.0+ only)

### Examples

- To install `PHP 8.4` without debugging symbols and non thread safe:

```bash
./install.sh 8.4
```

- or, to install `PHP 8.4` with debugging symbols and thread safe:

```bash
./install.sh 8.4 debug zts
```

- or, to install `PHP 8.4` with AddressSanitizer (for memory error detection):

```bash
./install.sh 8.4 asan
```

- Finally, test your PHP version:

```bash
php -v
# or for ASAN builds:
ASAN_OPTIONS=detect_leaks=0 php -v
```

**Notes:**

- All PHP versions have the prefix `/usr` and the directory structure will be same as that of the official Debian builds.
- Any pre-existing extensions INI configuration for the PHP version will be removed upon installation.
- The installer will switch to the PHP version you installed.
- To see how long each step takes, run `PHP_BUILDER_TIMINGS=1 ./install.sh 8.5`. You can also set `PHP_BUILDER_TIMINGS` to a file path to append timings in milliseconds and exit codes. Downloads and package installation run concurrently, so use `total` for elapsed time.
- When setup-php installs PHP directly from php-builder, it normally installs runtime libraries. If your workflow compiles extensions that need additional development headers, set `PHP_BUILDER_DEPS: full` in the setup-php step's `env`.


## Extensions

<ul><li><details>
  <summary>Expand to check the extensions installed along with PHP.</summary>
  <br>

`amqp`, `apcu`, `ast`, `bcmath`, `bz2`, `calendar`, `Core`, `ctype`, `curl`, `date`, `dba`, `dom`, `ds`, `enchant`, `exif`, `FFI`, `fileinfo`, `filter`, `ftp`, `gd`, `gettext`, `gmp`, `hash`, `iconv`, `igbinary`, `imagick`, `imap`, `intl`, `json`, `ldap`, `libxml`, `mbstring`, `memcache`, `memcached`, `mongodb`, `msgpack`, `mysqli`, `mysqlnd`, `odbc`, `openssl`, `pcntl`, `pcov`, `pcre`, `PDO`, `pdo_dblib`, `PDO_Firebird`, `pdo_mysql`, `PDO_ODBC`, `pdo_pgsql`, `pdo_sqlite`, `pdo_sqlsrv`, `pgsql`, `Phar`, `posix`, `pspell`, `readline`, `redis`, `Reflection`, `session`, `shmop`, `SimpleXML`, `soap`, `sockets`, `sodium`, `SPL`, `sqlite3`, `sqlsrv`, `standard`, `sysvmsg`, `sysvsem`, `sysvshm`, `tidy`, `tokenizer`, `xdebug`, `xml`, `xmlreader`, `xmlwriter`, `xsl`, `zip`, `zlib`, `Xdebug`, `Zend OPcache`

</details></li></ul>

- Extension PCOV is disabled by default as Xdebug is enabled.

- You can switch to PCOV by disabling Xdebug using `phpdismod` and enabling it using `phpenmod`.

```bash
phpdismod -v <ALL|php-version> -s <ALL|sapi-name> xdebug
phpenmod -v <ALL|php-version> -s <ALL|sapi-name> pcov
```

- `PECL` is also installed along with PHP, so compatible extensions can also be installed using it. These will be enabled using the `pecl.ini` module which is linked to all SAPIs.

```bash
pecl install <extension>
```

## JIT

PHP 8.0 and above versions have a JIT(Just-In-Time) compiler.

It is disabled by default, and can be enabled by the following steps:

- First, disable Xdebug and PCOV as they are not compatible with JIT.

```bash
phpdismod -v <ALL|php-version> -s <ALL|sapi-name> xdebug pcov
```

- Then enable JIT using the `switch_jit` script for the same PHP versions and SAPIs.

```bash
switch_jit -v <ALL|php-version> -s <ALL|sapi-name> enable -m <jit_mode> -b <jit_buffer_size>
```

If you do not specify `-m` or `-b`, the default for JIT mode is `tracing`, and for JIT buffer size it is `128M`.

- If you get a warning about incompatible extensions, check if you installed any other third-party extensions which are incompatible with JIT.

To disable JIT:

```bash
switch_jit -v <php-version> -s <ALL|sapi-name> disable
```

## ASAN (AddressSanitizer)

PHP 8.0 and above versions have builds with AddressSanitizer (ASAN) and UndefinedBehaviorSanitizer (UBSan) enabled. These builds are useful for detecting memory issues.

To install an ASAN build:

```bash
./install.sh 8.4 asan
```

You can combine ASAN with Thread Safe (`zts`):

```bash
# ASAN + Thread Safe
./install.sh 8.4 zts asan
```

**Notes:**

- ASAN builds are only available for PHP 8.0 and above.
- ASAN builds are unstripped and include debug symbols by default for readable stack traces (no separate `debug` option is needed).
- ASAN builds are compiled with `-O1 -fno-omit-frame-pointer -fno-optimize-sibling-calls` as recommended for AddressSanitizer.
- Running PHP with ASAN will be slower than regular builds due to the instrumentation overhead.
- Disable Zend's allocator with `USE_ZEND_ALLOC=0` so ASAN can detect errors within PHP allocations.
- Set `ZEND_DONT_UNLOAD_MODULES=1` so extension stack frames stay symbolized in shutdown and leak reports.
- Some bundled extensions may report leaks at shutdown; pass `ASAN_OPTIONS=detect_leaks=0` if you only want memory-error checks, or run with `php -n` / a suppression file when using `detect_leaks=1`:
```bash
USE_ZEND_ALLOC=0 ZEND_DONT_UNLOAD_MODULES=1 ASAN_OPTIONS=detect_leaks=0 php your_script.php
```
- When building your own extension with `phpize` against an ASAN build, pass sanitizer flags explicitly (`-fno-sanitize=object-size` avoids false positives on Zend's `zend_function` union):
```bash
phpize
CFLAGS="-O1 -g -fsanitize=address,undefined -fno-sanitize=object-size -fno-omit-frame-pointer -fno-optimize-sibling-calls" \
CXXFLAGS="-O1 -g -fsanitize=address,undefined -fno-sanitize=object-size -fno-omit-frame-pointer -fno-optimize-sibling-calls" \
LDFLAGS="-fsanitize=address,undefined" \
./configure
make -j"$(nproc)"
```

## SAPI support

These SAPIs are installed by default:

- `apache2-handler`
- `cli`
- `cgi`
- `embed`
- `fpm`
- `phpdbg`

These SAPI:server configurations can be set up with the `switch_sapi` script:

- `apache:apache` (apache2-handler with Apache)
- `fpm:apache` (php-fpm with Apache)
- `cgi:apache` (php-cgi with Apache)
- `fpm:nginx` (php-fpm with Nginx)

```bash
switch_sapi -v <php-version> -s <sapi|sapi:server>
```

**Note:** When you run `switch_sapi`, the servers will have the default document root `/var/www/html`.

## Builds

The following releases have `nts` and `zts` builds for the following PHP versions along with builds with and without debugging symbols. PHP 8.0+ versions also include AddressSanitizer (ASAN) builds for memory error detection.

- [PHP 8.7.0-dev](https://github.com/shivammathur/php-builder/releases/tag/8.7)
- [PHP 8.6.x](https://github.com/shivammathur/php-builder/releases/tag/8.6)
- [PHP 8.5.x](https://github.com/shivammathur/php-builder/releases/tag/8.5)
- [PHP 8.4.x](https://github.com/shivammathur/php-builder/releases/tag/8.4)
- [PHP 8.3.x](https://github.com/shivammathur/php-builder/releases/tag/8.3)
- [PHP 8.2.x](https://github.com/shivammathur/php-builder/releases/tag/8.2)
- [PHP 8.1.34](https://github.com/shivammathur/php-builder/releases/tag/8.1)
- [PHP 8.0.30](https://github.com/shivammathur/php-builder/releases/tag/8.0)
- [PHP 7.4.33](https://github.com/shivammathur/php-builder/releases/tag/7.4)
- [PHP 7.3.33](https://github.com/shivammathur/php-builder/releases/tag/7.3)
- [PHP 7.2.34](https://github.com/shivammathur/php-builder/releases/tag/7.2)
- [PHP 7.1.33](https://github.com/shivammathur/php-builder/releases/tag/7.1)
- [PHP 7.0.33](https://github.com/shivammathur/php-builder/releases/tag/7.0)
- [PHP 5.6.40](https://github.com/shivammathur/php-builder/releases/tag/5.6)

## Uninstall

- Fetch the installer:

```bash
curl -sSLO https://github.com/shivammathur/php-builder/releases/latest/download/install.sh
chmod a+x ./install.sh
```

- Then, to remove `PHP 8.4`:

```bash
./install.sh --remove 8.4
```

or, to remove `PHP 8.3`:

```bash
./install.sh --remove 8.3
```

## Related Projects
- [shivammathur/homebrew-php](https://github.com/shivammathur/homebrew-php)
- [shivammathur/php-builder-windows](https://github.com/shivammathur/php-builder-windows)
- [shivammathur/setup-php](https://github.com/shivammathur/setup-php)

## License

The scripts and documentation in this project are under the [MIT license](LICENSE). This project has multiple [dependencies](#dependencies). Their licenses can be found in their respective repositories.

## Dependencies

- [AMQP](https://github.com/php-amqp/php-amqp "AMQP PHP Extension")
- [APCU](https://github.com/krakjoe/apcu "APCU PHP Extension")
- [AST](https://github.com/nikic/php-ast "AST PHP Extension")
- [igbinary](https://github.com/igbinary/igbinary "Igbinary PHP Extension")
- [Imagick](https://github.com/Imagick/imagick "Imagick PHP Extension")
- [Memcache](https://github.com/websupport-sk/pecl-memcache "Memcache PHP Extension")
- [Memcached](https://github.com/php-memcached-dev/php-memcached "Memcached PHP Extension")
- [Msgpack](https://github.com/msgpack/msgpack-php "Msgpack PHP Extension")
- [Msphpsql](https://github.com/microsoft/msphpsql "Sqlsrv and pdo_sqlsrv extensions")
- [PEAR](https://github.com/pear/pear-core "PEAR PHP extension installer")
- [PCOV](https://github.com/krakjoe/pcov "PCOV PHP Extension")
- [PHP](https://github.com/php/php-src "PHP Upstream project")
- [php-build](https://github.com/php-build/php-build "php-build project")
- [PhpRedis](https://github.com/phpredis/phpredis "Redis PHP Extension")
- [Xdebug](https://github.com/xdebug/xdebug "Xdebug PHP Extension")
- [YAML](https://github.com/php/pecl-file_formats-yaml "YAML PHP Extension")
