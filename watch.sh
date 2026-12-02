#!/usr/bin/env bash
# Update notifications: one GitHub release per new upstream version of every
# third-party package a setup.sh server runs, so "Watch -> Custom ->
# Releases" on this repository mails the operator each update.  A release
# whose title starts with [SECURITY] is a security update.
#
# Watched:
#   * every source archive the compiled builds fetch (PHP per series from
#     8.1 up, nginx, Valkey and all their libraries, mimalloc, aws-lc,
#     ImageMagick/imagick), looked up with the servers' own latest_of;
#   * Centrifugo, the newest release of the major setup.sh pins;
#   * the LLVM/Clang release the builds compile with (apt.llvm.org);
#   * Elasticsearch 9.x (Elastic's apt repository) and Node.js (NodeSource,
#     the major setup.sh installs);
#   * the Ubuntu packages in ubuntu-packages.txt (MariaDB, the kernel,
#     OpenSSH, ...) on every supported LTS from 22.04 up, from Launchpad.
#
# versions.tsv holds the last version seen of each.  A component seen for
# the first time is recorded without a release (no flood on the first run
# or when the list grows); a changed version gets a release, then the new
# version is recorded.  The workflow commits versions.tsv.
# shellcheck disable=SC2016 # backticks are Markdown in the release notes
set -Eeuo pipefail
export LC_ALL=C
REPO=${GITHUB_REPOSITORY:?run from GitHub Actions or set GITHUB_REPOSITORY=owner/name}
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
STATE=${WATCH_STATE:-$HERE/versions.tsv}
PKGS=$HERE/ubuntu-packages.txt
# Set to 1 to print what would be released without creating anything.
DRY_RUN=${DRY_RUN:-0}
# shellcheck disable=SC2034 # read by bootstrap.sh
BOOT_NAME=watch
# shellcheck source=bootstrap.sh
. "$HERE/bootstrap.sh"

TODAY=$(date -u +%F)
declare -A VER SINCE
if [[ -f $STATE ]]; then
  while IFS=$'\t' read -r k v d; do
    [[ -z $k || $k == component ]] && continue
    VER[$k]=$v SINCE[$k]=$d
  done < "$STATE"
fi
NEW=0 SEC=0 BASE=0 FAILED=0

# A git tag from free text: Ubuntu versions carry ':' and '~'.
tag_of() { printf '%s' "$1" | tr -c 'A-Za-z0-9._+-' '_'; }

# Is version $2 newer than $1?  Debian ordering for Ubuntu packages and
# Elasticsearch, sort -V for everything else; a lookup that answers with an
# older version (a fallback source behind the main one) never notifies.
newer() { # old new [deb]
  if [[ ${3:-} == deb ]]; then dpkg --compare-versions "$2" gt "$1"
  else [[ $1 != "$2" && $(printf '%s\n%s\n' "$1" "$2" | sort -V | tail -n 1) == "$2" ]]
  fi
}

# note KEY VERSION SECURITY TITLE BODY [deb]
#   SECURITY: yes, no or unknown.
note() {
  local key=$1 v=$2 sec=$3 title=$4 body=$5 order=${6:-} old tag head
  old=${VER[$key]:-}
  if [[ -z $old ]]; then
    VER[$key]=$v SINCE[$key]=$TODAY; BASE=$(( BASE + 1 ))
    echo "baseline $key $v"; return 0
  fi
  [[ $old == "$v" ]] && return 0
  if ! newer "$old" "$v" "$order"; then
    echo "::warning::$key: upstream answered $v, older than the recorded $old; kept"
    return 0
  fi
  tag=$(tag_of "$key-$v")
  case $sec in
    yes) head="[SECURITY] "; SEC=$(( SEC + 1 )) ;;
    *)   head="" ;;
  esac
  body="**$title**: \`$old\` → \`$v\`

$(case $sec in
  yes) echo "**Security update.**" ;;
  no) echo "No security fix announced." ;;
  *) echo "Security content not announced in a machine-readable form; check the changelog." ;;
esac)

$body

---
Previous version recorded since ${SINCE[$key]:-?}.  Mirror: https://github.com/$REPO/releases"
  echo "${head}$title $v (was $old)"
  if (( DRY_RUN )); then
    printf '%s\n\n' "$body"
  elif gh release view "$tag" -R "$REPO" >/dev/null 2>&1; then
    echo "  release $tag already exists (state not committed last run)"
  elif ! gh release create "$tag" -R "$REPO" --target "${GITHUB_SHA:-main}" --latest=false \
         --title "${head}$title $v" --notes "$body" >/dev/null; then
    echo "::error::$key: could not create release $tag; the old version stays recorded"
    FAILED=1; return 0
  fi
  VER[$key]=$v SINCE[$key]=$TODAY; NEW=$(( NEW + 1 ))
}

# Release notes of a GitHub release mention a CVE or a security fix?
gh_security() { # repo tag...
  local repo=$1 t b; shift
  for t in "$@"; do
    if b=$(gh api "repos/$repo/releases/tags/$t" --jq '.body // ""' 2>/dev/null); then
      if grep -qiE 'CVE-[0-9]{4}-[0-9]+|security (fix|issue|advisor|vulnerab|release|update|patch)|vulnerabilit|urgency:? *security' <<<"$b"
      then echo yes; else echo no; fi
      return 0
    fi
  done
  echo unknown
}

# --- Source builds --------------------------------------------------------
# What --optimize does with a new release, per build.
APPLY_PHP='`setup.sh --optimize` rebuilds PHP with it (lookups are cached for an hour).'
APPLY_NGINX='`setup.sh --optimize` rebuilds nginx with it (lookups are cached for an hour).'
APPLY_BOTH='`setup.sh --optimize` rebuilds PHP and nginx with it (lookups are cached for an hour).'
APPLY_VALKEY='`setup.sh --optimize` rebuilds Valkey with it (lookups are cached for an hour).'
APPLY_IMAGICK='`setup.sh --optimize` rebuilds PHP with it on servers that enabled the imagick extension.'
APPLY_CENTRIFUGO='Pinned in `centrifugo-build.conf` until the USS Accelerator add-on is re-verified on it; a ubuntu-setup-script release moves the pin, then `setup.sh --optimize` installs it.  Servers set to `setup.sh --centrifugo version=latest` get it on the next `--optimize`.'

# component | GitHub repo | release tag ({v} = version) | changelog | apply
WATCH_BUILD=(
  "openssl|openssl/openssl|openssl-{v}|https://github.com/openssl/openssl/releases/tag/openssl-{v}|$APPLY_PHP"
  "aws-lc|aws/aws-lc|v{v}|https://github.com/aws/aws-lc/releases/tag/v{v}|$APPLY_NGINX"
  "pcre2|PCRE2Project/pcre2|pcre2-{v}|https://github.com/PCRE2Project/pcre2/releases/tag/pcre2-{v}|$APPLY_BOTH"
  "zlib-ng|zlib-ng/zlib-ng|{v}|https://github.com/zlib-ng/zlib-ng/releases/tag/{v}|$APPLY_BOTH"
  "zlib|madler/zlib|v{v}|https://github.com/madler/zlib/releases/tag/v{v}|Used only with PHP_BUILD_ZLIB=zlib. $APPLY_PHP"
  "libxml2|-|-|https://gitlab.gnome.org/GNOME/libxml2/-/releases/v{v}|$APPLY_PHP"
  "libsodium|jedisct1/libsodium|{v}-RELEASE|https://github.com/jedisct1/libsodium/releases/tag/{v}-RELEASE|$APPLY_PHP"
  "gmp|-|-|https://gmplib.org/#RELEASES|$APPLY_PHP"
  "libiconv|-|-|https://savannah.gnu.org/news/?group=libiconv|$APPLY_PHP"
  "curl|curl/curl|curl-{_v}|https://curl.se/changes.html|$APPLY_PHP Security advisories: https://curl.se/docs/security.html"
  "libjpeg-turbo|libjpeg-turbo/libjpeg-turbo|{v}|https://github.com/libjpeg-turbo/libjpeg-turbo/releases/tag/{v}|$APPLY_PHP"
  "libpng|pnggroup/libpng|v{v}|https://github.com/pnggroup/libpng/releases/tag/v{v}|$APPLY_PHP"
  "libwebp|webmproject/libwebp|v{v}|https://chromium.googlesource.com/webm/libwebp/+/refs/tags/v{v}/NEWS|$APPLY_PHP"
  "libzip|nih-at/libzip|v{v}|https://github.com/nih-at/libzip/releases/tag/v{v}|$APPLY_PHP"
  "sqlite|-|-|https://www.sqlite.org/releaselog/{_v}.html|$APPLY_PHP"
  "icu|unicode-org/icu|release-{v}|https://github.com/unicode-org/icu/releases|Built only for intl. $APPLY_PHP"
  "redis|phpredis/phpredis|{v}|https://github.com/phpredis/phpredis/releases/tag/{v}|$APPLY_PHP"
  "igbinary|igbinary/igbinary|{v}|https://github.com/igbinary/igbinary/releases/tag/{v}|$APPLY_PHP"
  "imagemagick|ImageMagick/ImageMagick|{v}|https://github.com/ImageMagick/ImageMagick/releases/tag/{v}|$APPLY_IMAGICK"
  "imagick|Imagick/imagick|{v}|https://pecl.php.net/package-changelog.php?package=imagick|$APPLY_IMAGICK"
  "mimalloc|microsoft/mimalloc|v{v}|https://github.com/microsoft/mimalloc/releases/tag/v{v}|$APPLY_PHP"
  "brotli|google/brotli|v{v}|https://github.com/google/brotli/releases/tag/v{v}|$APPLY_NGINX"
  "ngx-brotli|-|-|https://github.com/google/ngx_brotli/commits/master|$APPLY_NGINX"
  "valkey|valkey-io/valkey|{v}|https://github.com/valkey-io/valkey/releases/tag/{v}|$APPLY_VALKEY"
  "centrifugo|centrifugal/centrifugo|v{v}|https://github.com/centrifugal/centrifugo/releases/tag/v{v}|$APPLY_CENTRIFUGO"
)

# {v} -> the version, {_v} -> the version with '_' for '.'.
sub() { local s=${1//\{v\}/$v}; s=${s//\{_v\}/${v//./_}}; printf '%s' "$s"; }

for row in "${WATCH_BUILD[@]}"; do
  IFS='|' read -r comp repo tagt url apply <<<"$row"
  case $comp in
    # A release binary, not in the build tools' latest_of: the newest of the
    # major centrifugo-build.conf pins.
    centrifugo) v=$(centrifugo_latest 2>/dev/null) || v="" ;;
    *) v=$(latest_of "$comp" 2>/dev/null) || v="" ;;
  esac
  if [[ -z $v ]]; then echo "::warning::$comp: cannot resolve the newest release"; continue; fi
  sec=unknown
  case $comp in
    ngx-brotli) sec=no ;;
    # curl lists every CVE with the release that fixed it.
    curl)
      if j=$(curl -fsSL --retry 2 https://curl.se/docs/vuln.json 2>/dev/null); then
        if jq -e --arg v "$v" '[.[] | .affected[]?.ranges[]?.events[]? | .fixed? // empty] | index($v)' >/dev/null 2>&1 <<<"$j"
        then sec=yes; else sec=no; fi
      fi ;;
    sqlite) url=https://www.sqlite.org/releaselog/${v//./_}.html ;;
    icu) sec=$(gh_security "$repo" "release-${v//./-}" "release-$v") ;;
    *) [[ $repo != - ]] && sec=$(gh_security "$repo" "$(sub "$tagt")") ;;
  esac
  note "$comp" "$v" "$sec" "$comp" "Changelog: $(sub "$url")

Apply: $apply"
done

# nginx: CHANGES marks security fixes with "*) Security:".
if v=$(latest_of nginx 2>/dev/null) && [[ -n $v ]]; then
  sec=unknown
  if changes=$(curl -fsSL --retry 2 https://nginx.org/en/CHANGES 2>/dev/null); then
    if awk -v v="$v" '/^Changes with nginx / { on = ($4 == v) } on' <<<"$changes" | grep '\*) Security:' >/dev/null
    then sec=yes; else sec=no; fi
  fi
  note nginx "$v" "$sec" nginx "Changelog: https://nginx.org/en/CHANGES
Advisories: https://nginx.org/en/security_advisories.html

Apply: $APPLY_NGINX"
else
  echo "::warning::nginx: cannot resolve the newest release"
fi

# PHP: the newest release of every series from 8.1 up; php.net tags
# security releases.
newest=$(php_newest_release || true)
nx=${newest%.*} nmaj=${newest%%.*}
[[ $nmaj =~ ^[0-9]+$ ]] || { echo "::warning::cannot resolve the newest PHP release; trying 8.x"; nx="" nmaj=8; }
for (( maj = 8; maj <= nmaj; maj++ )); do
  for (( min = (maj == 8 ? 1 : 0); ; min++ )); do
    x=$maj.$min
    if [[ -n $nx ]] && ! ver_ge "$nx" "$x"; then break; fi
    v=$(latest_of php "$x" 2>/dev/null) || v=""
    [[ $v == "$x".* ]] || break
    sec=unknown
    if j=$(curl -fsSL --retry 2 "https://www.php.net/releases/?json&version=$v" 2>/dev/null); then
      if jq -e '(.tags // []) | index("security")' >/dev/null 2>&1 <<<"$j"; then sec=yes; else sec=no; fi
    fi
    note "php-$x" "$v" "$sec" "PHP" "Changelog: https://www.php.net/ChangeLog-$maj.php#$v

Apply: \`setup.sh --optimize\` rebuilds PHP $x with it on servers running that series."
  done
done

# PHP 8.1 builds with the newest OpenSSL 3.x.
if v=$(latest_of openssl 8.1 2>/dev/null) && [[ -n $v && $v == 3.* ]]; then
  note openssl-3 "$v" "$(gh_security openssl/openssl "openssl-$v")" "OpenSSL 3 (PHP 8.1)" \
    "Changelog: https://github.com/openssl/openssl/releases/tag/openssl-$v

Apply: \`setup.sh --optimize\` rebuilds PHP 8.1 with it."
fi

# LLVM/Clang: the compiler of every build; the newest point release of the
# major apt.llvm.org carries.
if n=$(latest_of llvm 2>/dev/null) && [[ $n =~ ^[0-9]+$ ]]; then
  v=$(git_latest llvm/llvm-project "^llvmorg-($n\\.[0-9]+\\.[0-9]+)\$")
  if [[ -n $v ]]; then
    note llvm "$v" no "LLVM/Clang" "Changelog: https://github.com/llvm/llvm-project/releases/tag/llvmorg-$v

Apply: the compiler of the PHP, nginx and Valkey builds.  \`setup.sh --optimize\` installs it from apt.llvm.org on the next rebuild; a new release alone is no reason to rebuild."
  fi
else
  echo "::warning::llvm: cannot resolve the newest release"
fi

# --- apt-installed packages ----------------------------------------------
APT_APPLY='Apply: `setup.sh --optimize` does not upgrade apt packages.  On each server: `apt-get update && apt-get upgrade`'

if es=$(es_latest) && [[ -n $es ]]; then
  read -r v _ _ <<<"$es"
  note elasticsearch "$v" unknown "Elasticsearch" "Release notes: https://www.elastic.co/docs/release-notes/elasticsearch
Security announcements: https://discuss.elastic.co/c/announcements/security-announcements/31

$APT_APPLY (then restart elasticsearch)." deb
else
  echo "::warning::elasticsearch: cannot read $ES_APT"
fi

# Node.js: the major setup.sh installs from NodeSource.
node_major=$(curl -fsSL --retry 2 "$USS_RAW/setup.sh" 2>/dev/null \
  | sed -nE 's/^NODE_MAJOR="\$\{SETUP_NODE_MAJOR:-\$\{NODE_MAJOR:-([0-9]+)\}\}"$/\1/p' | head -n 1)
if [[ $node_major =~ ^[0-9]+$ ]] && idx=$(curl -fsSL --retry 2 https://nodejs.org/dist/index.json 2>/dev/null); then
  read -r v s < <(jq -r --arg p "v$node_major." \
    '[.[] | select(.version | startswith($p))][0] | "\(.version | ltrimstr("v")) \(.security)"' <<<"$idx")
  if [[ -n ${v:-} && $v != null ]]; then
    [[ $s == true ]] && s=yes || s=no
    note "nodejs-$node_major" "$v" "$s" "Node.js" "Changelog: https://nodejs.org/en/blog/release/v$v

$APT_APPLY (NodeSource can trail nodejs.org by a day; restart the Node apps)."
  fi
else
  echo "::warning::nodejs: cannot resolve the major setup.sh installs or nodejs.org's index"
fi

# Ubuntu: each package of ubuntu-packages.txt on each supported LTS
# (22.04 and up, even years, .04).  Release, Updates and Security pockets;
# a version in the Security pocket is a security update.
LP=https://api.launchpad.net/1.0/ubuntu
mapfile -t SERIES < <(curl -fsSL --retry 3 "$LP/series" 2>/dev/null | jq -r '.entries[]
  | select(.status == "Supported" or .status == "Current Stable Release")
  | select(.version | test("^[0-9]*[02468]\\.04$"))
  | select((.version | split(".")[0] | tonumber) >= 22)
  | "\(.name) \(.version)"' | sort -k2 -V)
(( ${#SERIES[@]} )) || { echo "::error::Launchpad: no supported Ubuntu LTS found"; FAILED=1; }
mapfile -t PACKAGES < <(sed -E 's/#.*//; s/[[:space:]]+//g; /^$/d' "$PKGS")
for sv in "${SERIES[@]}"; do
  read -r name ver <<<"$sv"
  for pkg in "${PACKAGES[@]}"; do
    if ! j=$(curl -fsSL --retry 3 --get "$LP/+archive/primary" \
        --data-urlencode ws.op=getPublishedSources --data-urlencode "source_name=$pkg" \
        --data-urlencode exact_match=true --data-urlencode "distro_series=$LP/$name" \
        --data-urlencode status=Published 2>/dev/null); then
      echo "::warning::Launchpad: $pkg on $name did not answer"; continue
    fi
    # Packages a series does not carry (mariadb-10.6 after 22.04) are skipped.
    mapfile -t rows < <(jq -r '.entries[] | select(.pocket == "Release" or .pocket == "Updates" or .pocket == "Security")
      | "\(.pocket) \(.source_package_version)"' <<<"$j")
    (( ${#rows[@]} )) || continue
    best=""
    for r in "${rows[@]}"; do
      v=${r#* }
      if [[ -z $best ]] || dpkg --compare-versions "$v" gt "$best"; then best=$v; fi
    done
    sec=no
    for r in "${rows[@]}"; do [[ $r == "Security $best" ]] && sec=yes; done
    extra=""
    case $pkg in
      linux*|intel-microcode|amd64-microcode) extra=" Takes effect after a reboot." ;;
      mariadb*) extra=" Restarts MariaDB." ;;
    esac
    note "ubuntu-$ver-$pkg" "$best" "$sec" "$pkg (Ubuntu $ver)" "Changelog: https://launchpad.net/ubuntu/+source/$pkg/$best
Ubuntu Security Notices: https://ubuntu.com/security/notices?release=$name

$APT_APPLY on the Ubuntu $ver servers.$extra" deb
  done
done

# --- State ------------------------------------------------------------------
{
  printf 'component\tversion\tsince\n'
  for k in "${!VER[@]}"; do printf '%s\t%s\t%s\n' "$k" "${VER[$k]}" "${SINCE[$k]}"; done | sort
} > "$STATE.new"
mv "$STATE.new" "$STATE"
echo "new $NEW (security $SEC), first seen $BASE, tracked ${#VER[@]}"
exit "$FAILED"
