#!/usr/bin/env bash
# Refresh the mirror: the newest release of every source archive the
# compiled builds of ubuntu-setup-script 1.22 download (php-fpm and the php
# CLI, nginx, Valkey), fetched and checked by the same code the servers run
# (tools/build-common.sh, plus tools/php-build.sh for SQLite and ICU), then
# added as a release asset.  One release per component (tag = component
# name); SHA256SUMS in each release lists every file it holds.  A file
# already mirrored is never replaced: if the upstream file under the same
# name changed, the run fails and says so.
#
# nginx: each tarball is mirrored with its nginx.org .asc signature next to
# it.  A server verifies the PGP signature of every nginx tarball, mirrored
# ones too, and refuses a tarball without one.  This run adds a tarball only
# after its signature checked out against the pinned nginx.org keys.
#
# Also copies, not built from source: the Elasticsearch .deb and the
# Centrifugo release binaries (each checked against its upstream digests).
set -Eeuo pipefail
export LC_ALL=C
REPO=${GITHUB_REPOSITORY:?run from GitHub Actions or set GITHUB_REPOSITORY=owner/name}
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck disable=SC2034 # read by bootstrap.sh
BOOT_NAME=mirror
# shellcheck source=bootstrap.sh
. "$HERE/bootstrap.sh"

# Every component the three build tools fetch, except LLVM (apt.llvm.org,
# then LLVM's own GitHub release; its Linux tarball is close to GitHub's
# 2 GiB asset limit).  zlib-ng is the default; zlib is the PHP_BUILD_ZLIB=zlib
# alternative.  ICU is built only for intl; ImageMagick and imagick only for
# the opt-in imagick extension.  aws-lc is nginx's TLS library, mimalloc
# PHP's allocator.
COMPONENTS=(openssl aws-lc pcre2 zlib-ng zlib libxml2 libsodium gmp libiconv
            curl libjpeg-turbo libpng libwebp libzip sqlite icu redis igbinary
            imagemagick imagick mimalloc nginx brotli ngx-brotli valkey)
FAIL=0
ADDED=0 KEPT=0 MISSED=0

publish() { # component file
  local comp=$1 f=$2 base sum have
  base=${f##*/}
  sum=$(sha256sum "$f" | awk '{print $1}')
  if ! gh release view "$comp" -R "$REPO" >/dev/null 2>&1; then
    gh release create "$comp" -R "$REPO" --title "$comp" \
      --notes "Unmodified upstream source archives of $comp, mirrored for ubuntu-setup-script's compiled builds. SHA256SUMS lists every file." >/dev/null
  fi
  rm -f "$WORK/SHA256SUMS"
  gh release download "$comp" -R "$REPO" -p SHA256SUMS -D "$WORK" >/dev/null 2>&1 || : > "$WORK/SHA256SUMS"
  have=$(awk -v f="$base" '$2 == f { print $1; exit }' "$WORK/SHA256SUMS")
  if [[ -n $have ]]; then
    if [[ $have != "$sum" ]]; then
      echo "::error::$comp/$base changed upstream (mirrored $have, now $sum); the mirrored copy is kept"
      FAIL=1
    fi
    KEPT=$(( KEPT + 1 ))
    return 0
  fi
  gh release upload "$comp" -R "$REPO" "$f" >/dev/null
  printf '%s  %s\n' "$sum" "$base" >> "$WORK/SHA256SUMS"
  gh release upload "$comp" -R "$REPO" "$WORK/SHA256SUMS" --clobber >/dev/null
  echo "added $comp/$base"
  ADDED=$(( ADDED + 1 ))
}

mirror_one() { # component version
  local f
  if f=$(fetch_component "$1" "$2"); then
    # fetch_nginx_signed returns the tarball only when FILE.asc verified.
    # The signature goes up first, so the tarball is never there without it.
    if [[ $1 == nginx ]]; then
      [[ -s $f.asc ]] || { echo "::error::nginx $2: no verified .asc beside the tarball"; FAIL=1; return 0; }
      publish nginx "$f.asc"
    fi
    publish "$1" "$f"
  else
    echo "::warning::$1 $2: no upstream source answered (or nothing verified); nothing mirrored this run"
    MISSED=$(( MISSED + 1 ))
  fi
}

for c in "${COMPONENTS[@]}"; do
  if v=$(latest_of "$c"); [[ -n ${v:-} ]]; then mirror_one "$c" "$v"
  else echo "::warning::$c: cannot resolve the newest release"
  fi
done

# nginx-build.sh's fallback version: a fresh host whose branding patch fails
# on the newest mainline builds this one instead.
fb=$(sed -nE 's/^NGINX_FALLBACK_DEFAULT=([0-9]+\.[0-9]+\.[0-9]+)$/\1/p' "$WORK/nginx-build.sh" | sed -n 1p)
if [[ -n $fb && $fb != "$(latest_of nginx || true)" ]]; then mirror_one nginx "$fb"; fi

# PHP: the newest release of every series from 8.1 (the oldest the build
# recipe supports) up to the newest series php.net has released.
newest=$(php_newest_release || true)
nx=${newest%.*} nmaj=${newest%%.*}
[[ $nmaj =~ ^[0-9]+$ ]] || { echo "::warning::cannot resolve the newest PHP release; trying 8.x"; nx="" nmaj=8; }
for (( maj = 8; maj <= nmaj; maj++ )); do
  for (( min = (maj == 8 ? 1 : 0); ; min++ )); do
    x=$maj.$min
    if [[ -n $nx ]] && ! ver_ge "$nx" "$x"; then break; fi
    if v=$(latest_of php "$x"); [[ ${v:-} == "$x".* ]]; then mirror_one php "$v"
    else echo "php $x: no release"; break
    fi
  done
done

# PHP 8.1 builds with the newest OpenSSL 3.x (it does not compile against
# OpenSSL 4); php-build.sh's latest_of picks that line for series 8.1.
o3=$(latest_of openssl 8.1 || true)
if [[ -n $o3 && $o3 != "$(latest_of openssl || true)" ]]; then mirror_one openssl "$o3"; fi

# Elasticsearch (installed from Elastic's apt repository, not built): the
# newest 9.x amd64 .deb, checked against the SHA-256 of the apt index and
# Elastic's published .sha512 before it is added.  A copy for the day a
# version disappears upstream; servers still install it with apt.
if es=$(es_latest) && [[ -n $es ]]; then
  read -r esv esf essum <<<"$es"
  deb=$WORK/cache/src/${esf##*/}
  # Already mirrored: skip the 800 MB download (publish() would keep it anyway).
  if gh release view elasticsearch -R "$REPO" --json assets -q '.assets[].name' 2>/dev/null \
       | grep -xF "${deb##*/}" >/dev/null; then
    KEPT=$(( KEPT + 1 ))
  elif curl -fsSL --retry 3 --connect-timeout 20 --max-time 1800 "$ES_APT/$esf" -o "$deb" \
     && [[ $(sha256sum "$deb" | awk '{print $1}') == "$essum" ]] \
     && es512=$(curl -fsSL --retry 3 "https://artifacts.elastic.co/downloads/elasticsearch/${deb##*/}.sha512" | awk '{print $1}') \
     && [[ $(sha512sum "$deb" | awk '{print $1}') == "$es512" ]]; then
    publish elasticsearch "$deb"
    rm -f "$deb"
  else
    echo "::warning::elasticsearch $esv: download or checksum failed; nothing mirrored this run"
    MISSED=$(( MISSED + 1 ))
  fi
else
  echo "::warning::elasticsearch: cannot read $ES_APT"
fi

# Centrifugo (installed from its release binary, not built): the version
# centrifugo-build.conf pins, and the newest release of its major when
# that is newer (hosts set to version=latest).  Both linux tarballs, the
# release's checksums.txt and that file's Sigstore bundle.  Every file must
# match GitHub's release digest, and each tarball its checksums.txt line too,
# before anything is added.  The bundle and the checksums go up first, so a
# tarball is never there without them.  The runner has no cosign: GitHub's
# digest is the check here; a server with cosign verifies the bundle.
mirror_centrifugo() { # version
  local v=$1 a f want have digests line missing=0
  local -a assets=("centrifugo_${v}_checksums.txt.sigstore.json" "centrifugo_${v}_checksums.txt"
                   "centrifugo_${v}_linux_amd64.tar.gz" "centrifugo_${v}_linux_arm64.tar.gz")
  # Already mirrored: skip the 45 MB download (publish() would keep it anyway).
  have=$(gh release view centrifugo -R "$REPO" --json assets -q '.assets[].name' 2>/dev/null || true)
  for a in "${assets[@]}"; do grep -xF "$a" <<<"$have" >/dev/null || missing=1; done
  if (( ! missing )); then KEPT=$(( KEPT + ${#assets[@]} )); return 0; fi
  if ! digests=$(gh api "repos/$CENTRIFUGO_REPO/releases/tags/v$v" \
       --jq '.assets[] | "\(.digest // "-") \(.name)"' 2>/dev/null); then
    echo "::warning::centrifugo $v: no GitHub release digests; nothing mirrored this run"
    MISSED=$(( MISSED + 1 )); return 0
  fi
  for a in "${assets[@]}"; do
    f=$WORK/cache/src/$a
    want=$(awk -v f="$a" '$2 == f { sub(/^sha256:/, "", $1); print $1; exit }' <<<"$digests")
    if [[ ! $want =~ ^[0-9a-f]{64}$ ]] \
       || ! curl -fsSL --retry 3 --connect-timeout 20 --max-time 600 \
              "https://github.com/$CENTRIFUGO_REPO/releases/download/v$v/$a" -o "$f" \
       || [[ $(sha256sum "$f" | awk '{print $1}') != "$want" ]]; then
      echo "::warning::centrifugo $v: $a missing, unreachable or not matching GitHub's digest; nothing mirrored this run"
      MISSED=$(( MISSED + 1 )); return 0
    fi
    if [[ $a == *.tar.gz ]]; then
      line=$(awk -v f="$a" '$2 == f || $2 == "*" f { print $1; exit }' "$WORK/cache/src/centrifugo_${v}_checksums.txt")
      if [[ $line != "$want" ]]; then
        echo "::error::centrifugo $v: $a does not match centrifugo_${v}_checksums.txt; nothing mirrored"
        FAIL=1; return 0
      fi
    fi
  done
  for a in "${assets[@]}"; do publish centrifugo "$WORK/cache/src/$a"; done
}
cl=$(centrifugo_latest || true)
cp=$CENTRIFUGO_PIN
[[ $cp == latest ]] && cp=$cl
if [[ -n $cp ]]; then mirror_centrifugo "$cp"
else echo "::warning::centrifugo: cannot resolve the newest $CENTRIFUGO_MAJOR.x release"
fi
if [[ -n $cl && -n $cp && $cl != "$cp" ]] && ver_ge "$cl" "$cp"; then mirror_centrifugo "$cl"; fi

echo "added $ADDED, already mirrored $KEPT, unreachable $MISSED"
# A run that mirrored nothing at all is broken, not quiet.
(( ADDED + KEPT > 0 )) || { echo "::error::nothing could be mirrored"; FAIL=1; }
exit "$FAIL"
