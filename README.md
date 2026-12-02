# setup-build-sources

Update notifications and a mirror for the third-party packages of
[ubuntu-setup-script](https://github.com/droplinxuser/ubuntu-setup-script)
servers.  See [Update notifications](#update-notifications) to be told about
every new release, security releases marked.

The mirror holds the upstream source archives that
[ubuntu-setup-script](https://github.com/droplinxuser/ubuntu-setup-script)'s
compiled builds download.  Since 1.22 every PHP, nginx and Valkey on a
setup.sh host is built from source: php-fpm and the php CLI
(`tools/php-build.sh`), nginx (`tools/nginx-build.sh`) and Valkey
(`tools/valkey-build.sh`).  Centrifugo (`setup.sh --centrifugo`, 1.22.48)
is the one exception: its upstream release binary
(`tools/centrifugo-build.sh`).

Every download in those builds already has two upstream sources (the
project's own site, then its GitHub release or a second official mirror).
This repository is the third, tried only when both fail: a release deleted
or re-tagged upstream, a site down for hours, a mirror that stalls.

## Layout

* One **release per component**, tagged with the component's name:
  * PHP: `php` (the newest release of every series from 8.1 up), `redis`,
    `igbinary`, `sqlite`, `icu` (built only for `intl`), `mimalloc` (the
    allocator), `imagemagick` and `imagick` (the opt-in imagick
    extension), and the libraries
    PHP links: `openssl`, `pcre2`, `zlib-ng`, `zlib`, `libxml2`,
    `libsodium`, `gmp`, `libiconv`, `curl`, `libjpeg-turbo`, `libpng`,
    `libwebp`, `libzip`.
  * nginx: `nginx` (the newest mainline release, plus the fallback version
    `tools/nginx-build.sh` names), `aws-lc` (its TLS library), `brotli`,
    `ngx-brotli`, and the shared
    `openssl`, `pcre2` and `zlib-ng`.
  * Valkey: `valkey`.
  * Centrifugo: `centrifugo`, the version `centrifugo-build.conf`
    pins and the newest release of its major (for `version=latest`
    hosts): `centrifugo_X.Y.Z_linux_amd64.tar.gz`,
    `centrifugo_X.Y.Z_linux_arm64.tar.gz`, `centrifugo_X.Y.Z_checksums.txt`
    and its Sigstore bundle `centrifugo_X.Y.Z_checksums.txt.sigstore.json`.
  * Elasticsearch: `elasticsearch`, the newest 9.x amd64 `.deb` of
    Elastic's apt repository, checked against the apt index's SHA-256 and
    Elastic's `.sha512`.  A copy only: servers install it with apt.
* Its assets are the **unmodified** upstream archives under the file names
  the build tools use, plus a `SHA256SUMS` listing every one of them.
* The `nginx` release also holds each tarball's nginx.org signature,
  `nginx-X.Y.Z.tar.gz.asc`, next to it.
* Download URL: `https://github.com/droplinxuser/setup-build-sources/releases/download/<component>/<file>`.

LLVM is not mirrored: its first source is apt.llvm.org and its second is
LLVM's own GitHub release (a Linux tarball close to GitHub's 2 GiB asset
limit).  MariaDB and the other Ubuntu packages come from Ubuntu's archive,
which keeps every published version.  Both are watched (below).

The `angie` release is left as it was for 1.21 hosts.  Nothing new is added
to it.

## How it stays honest

* `mirror.sh` runs daily (`.github/workflows/mirror.yml`) with the same
  code the servers run (`tools/build-common.sh`, and `tools/php-build.sh`
  for SQLite and ICU), taken from ubuntu-setup-script's `main` branch
  (`USS_REF` picks another).  These archives are checked against their
  published checksum before they are added: the SHA-256 of PHP, OpenSSL,
  libxml2, curl, libsodium, libzip, PCRE2, libjpeg-turbo, ICU and zlib
  (GitHub's release digest), and SQLite's SHA3-256.  Valkey is added on
  its first-seen hash; the servers check it against valkey-io/valkey-hashes
  when they download it from the mirror.
* An nginx tarball is added only with a good PGP signature by one of the
  nginx.org keys pinned in `tools/build-common.sh`, and its `.asc` goes up
  first.
* A file is never replaced.  If an upstream file changes under the same
  name, the run fails and the mirrored copy stays.
* A server accepts a file from here only if it matches, in order: the
  upstream's published SHA-256, the hash it pinned on its own first download
  of that file, or this release's `SHA256SUMS`.
* nginx is stricter.  A server takes `nginx-X.Y.Z.tar.gz` and its `.asc`
  from here and checks the signature against the same pinned keys, exactly
  as for a download from nginx.org.  A tarball without a good signature is
  refused and the running nginx keeps serving.
* Valkey: a server checks the tarball against the SHA-256 in the Valkey
  project's valkey-hashes repository when that repository answers.
* Centrifugo: a file is added only when it matches GitHub's release digest,
  and each tarball its line of the release's `checksums.txt` too; the
  bundle and the checksums go up before the tarballs.  A server checks a
  mirrored tarball against GitHub's digest and `checksums.txt` exactly as
  for a GitHub download, and the bundle with `cosign verify-blob` when cosign
  is installed.

`SETUP_BUILD_MIRROR=off` turns the mirror off on a server;
`SETUP_BUILD_MIRROR=https://github.com/<you>/<fork>/releases/download` points
at a fork.

## Licences

The archives are the projects' own source releases, redistributed unmodified
under their own licences (PHP License, BSD-2-Clause for nginx, BSD-3-Clause
for Valkey, Apache-2.0 (Centrifugo among them), MIT, zlib, Unicode, public
domain for SQLite, LGPL/GPL, Elastic License 2.0 / AGPL-3.0 / SSPL for Elasticsearch, ...);
each archive carries its licence file.  The scripts in this
repository are MIT-licensed (`LICENSE`).

GitHub disables scheduled workflows in a repository with no activity for 60
days (it e-mails the owner first); re-enable it under Actions, or run the
workflow by hand.

## Update notifications

`watch.sh` runs every six hours (`.github/workflows/watch.yml`) and creates
one **release per new upstream version** of everything a server runs.  On
this repository choose **Watch → Custom → Releases**: GitHub then e-mails
(and shows in the notification inbox) each one.  The title says what
changed, and starts with **`[SECURITY]`** when it is a security update:

| Watched | Source of the version | Security flag from |
|---|---|---|
| PHP, newest of every series from 8.1 | php.net (the servers' `latest_of`) | php.net's `security` tag |
| nginx | nginx.org | `*) Security:` in nginx's CHANGES |
| Valkey, OpenSSL (and 3.x for PHP 8.1), aws-lc, PCRE2, zlib-ng, zlib, libxml2, libsodium, GMP, libiconv, curl, libjpeg-turbo, libpng, libwebp, libzip, SQLite, ICU, phpredis, igbinary, ImageMagick, imagick, mimalloc, brotli, ngx_brotli | the servers' own `latest_of` | curl's `vuln.json`; elsewhere a CVE or security wording in the GitHub release notes |
| Centrifugo, the newest release of the major setup.sh pins | its GitHub tags | a CVE or security wording in the GitHub release notes |
| LLVM/Clang (the compiler of the builds) | LLVM's releases, of the major apt.llvm.org carries | — |
| Elasticsearch 9.x | Elastic's apt repository | — (links Elastic's security announcements) |
| Node.js, the major setup.sh installs | nodejs.org | nodejs.org's `security` flag |
| MariaDB, the kernel, microcode, OpenSSH, OpenSSL, glibc, systemd, sudo, ... (`ubuntu-packages.txt`) on every supported LTS from 22.04 | Launchpad: Release, Updates and Security pockets | published to the Security pocket |

Each release names the old and new version, links the changelog, and says
how to apply it:

* **Source builds** (PHP, nginx, Valkey and their libraries): run
  `setup.sh --optimize` on each server; it rebuilds with the new release.
* **Centrifugo**: pinned by `centrifugo-build.conf` until the USS
  Accelerator add-on is re-verified on the new release; a ubuntu-setup-script
  release moves the pin.  Hosts set to `version=latest` take it on the next
  `--optimize`.
* **apt packages** (Ubuntu's, MariaDB, Elasticsearch, Node.js):
  `--optimize` does **not** upgrade them.  Run
  `apt-get update && apt-get upgrade` on each server (a kernel or microcode
  update also needs a reboot).

`versions.tsv` is the last version seen of each component (the workflow
commits it).  A component seen for the first time, the whole list on the
first run included, is recorded without a release, so the first
notification is a real update.  To follow another Ubuntu package, add its
**source** package name to `ubuntu-packages.txt`.  Run the workflow by hand
with *dry run* ticked to see what it would announce.

The `php`, `nginx`, ... releases above are the mirror; the
`<component>-<version>` releases are the notifications and carry no files.
