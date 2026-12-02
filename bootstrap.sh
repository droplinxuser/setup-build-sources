# shellcheck shell=bash
# Sourced by mirror.sh and watch.sh.  Fetches the build tools of
# ubuntu-setup-script (USS_REF, default main) and loads their functions, so
# both scripts resolve "the newest release" of a component with exactly the
# code the servers run: latest_of and fetch_component from
# tools/build-common.sh and tools/php-build.sh.  Also the Elasticsearch apt
# index reader and the Centrifugo pin both scripts share.
#   BOOT_NAME  names the work directory (mirror, watch).

WORK=${RUNNER_TEMP:-/tmp}/setup-build-${BOOT_NAME:-mirror}
# The branch of ubuntu-setup-script whose build tools say what to mirror.
USS_REF=${USS_REF:-main}
USS_RAW=${USS_RAW:-https://raw.githubusercontent.com/droplinxuser/ubuntu-setup-script/$USS_REF}
TOOLS_URL=${TOOLS_URL:-$USS_RAW/tools}
rm -rf "$WORK"; mkdir -p "$WORK/cache/src" "$WORK/none"
for t in build-common.sh php-build.sh nginx-build.sh; do
  curl -fsSL --retry 3 "$TOOLS_URL/$t" -o "$WORK/$t"
done
grep -q 'PHP_BUILD_SOURCE_ONLY' "$WORK/php-build.sh" \
  || { echo "::error::$TOOLS_URL/php-build.sh is older than 1.22 (no PHP_BUILD_SOURCE_ONLY); set USS_REF"; exit 1; }

# What php-build.sh and build-common.sh expect from the environment.  The
# config file does not exist, so every component resolves to "latest"; the
# mirror never falls back to itself.  PHP_BUILD_SOURCE_ONLY=1 loads the
# functions without running a command.
export SETUP_BUILD_MIRROR=off PHP_BUILD_SOURCE_ONLY=1
export PHP_BUILD_COMMON=$WORK/build-common.sh PHP_BUILD_CACHE=$WORK/cache
export PHP_BUILD_ROOT=$WORK/none PHP_BUILD_CONF=$WORK/none/php-build.conf
# shellcheck source=/dev/null
. "$WORK/php-build.sh"
# shellcheck disable=SC2034 # read by build-common.sh
LOG_TAG=setup-build-${BOOT_NAME:-mirror}

# Elasticsearch: lib/services.sh installs it from Elastic's 9.x apt
# repository.  Prints "VERSION FILENAME SHA256" of the newest amd64 package.
ES_APT=https://artifacts.elastic.co/packages/9.x/apt
es_latest() {
  curl -fsSL --retry 3 --connect-timeout 20 --max-time 300 \
      "$ES_APT/dists/stable/main/binary-amd64/Packages" 2>/dev/null \
    | awk '
        /^Package: / { p = $2 }
        /^Version: / { v = $2 }
        /^Filename: / { f = $2 }
        /^SHA256: / { s = $2 }
        /^$/ { if (p == "elasticsearch" && v != "" && f != "" && s != "") print v, f, s; p = v = f = s = "" }
        END { if (p == "elasticsearch" && v != "" && f != "" && s != "") print v, f, s }' \
    | sort -V -k1,1 | tail -n 1
}

# Centrifugo: tools/centrifugo-build.sh installs the upstream release binary
# (not a source build) at the version centrifugo-build.conf (the repo root,
# beside valkey-build.conf) pins, inside its major.  A ubuntu-setup-script
# ref older than 1.22.48 has no such file: 6.10.4, the release the USS
# Accelerator add-on was verified on.
CENTRIFUGO_REPO=centrifugal/centrifugo
CENTRIFUGO_PIN=6.10.4 CENTRIFUGO_MAJOR=6
if ! cconf=$(curl -fsSL --retry 3 "$USS_RAW/centrifugo-build.conf" 2>/dev/null); then
  echo "::warning::$USS_RAW/centrifugo-build.conf not readable; Centrifugo pin ${CENTRIFUGO_PIN} (major ${CENTRIFUGO_MAJOR}) assumed"
else
  cv=$(sed -nE "s/^CENTRIFUGO_VERSION=[\"']?([0-9]+\\.[0-9]+\\.[0-9]+|latest)[\"']?\$/\\1/p" <<<"$cconf" | sed -n 1p)
  cm=$(sed -nE "s/^CENTRIFUGO_MAJOR=[\"']?([0-9]+)[\"']?\$/\\1/p" <<<"$cconf" | sed -n 1p)
  [[ -n $cm ]] && CENTRIFUGO_MAJOR=$cm
  # shellcheck disable=SC2034 # read by mirror.sh
  [[ -n $cv ]] && CENTRIFUGO_PIN=$cv
fi
# The newest release of the pinned major (pre-releases such as v6.10.0-rc.1
# never match).
centrifugo_latest() {
  git_latest "$CENTRIFUGO_REPO" "^v(${CENTRIFUGO_MAJOR}\\.[0-9]+\\.[0-9]+)\$"
}
