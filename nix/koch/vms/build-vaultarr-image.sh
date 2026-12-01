#!/usr/bin/env bash
# Build and package the pinned Vaultarr source for the Koch VM.
set -euo pipefail

if [[ $# != 2 ]]; then
  echo "Usage: bash $0 SOURCE.tar.gz OUTPUT_DIRECTORY" >&2
  exit 2
fi

settings=$(dirname "${BASH_SOURCE[0]}")/vaultarr-settings.nix
revision=$(nix eval --raw --file "$settings" revision)
source_sha256=$(nix eval --raw --file "$settings" sourceSha256)
src=$1
out=$2
image="vaultarr-local:$revision"
archive="$out/vaultarr-$revision.tar.gz"

actual=$(sha256sum < "$src")
if [[ ${actual%% *} != "$source_sha256" ]]; then
  echo "Wrong Vaultarr source archive for revision $revision" >&2
  exit 1
fi
mkdir -p -- "$out"
if [[ -e $archive ]]; then
  echo "Refusing to overwrite $archive" >&2
  exit 1
fi

work=$(mktemp -d)
tmp=''
cleanup() {
  rm -rf -- "$work"
  if [[ -n $tmp ]]; then rm -f -- "$tmp"; fi
}
trap cleanup EXIT

tar --extract --gzip --file "$src" --directory "$work" --strip-components=1
# Upstream's Dockerfile copies these build metadata files into the release.
printf '%s\n' "$revision" > "$work/GIT_SHA"
printf '%s\n' main > "$work/GIT_BRANCH"
docker build --platform linux/amd64 --tag "$image" "$work"

tmp=$(mktemp -- "$out/.vaultarr-image.XXXXXXXX")
docker image save "$image" | gzip -1 > "$tmp"
# Publish only a complete archive; never clobber a previously staged build.
ln -T -- "$tmp" "$archive"
printf '%s\n' "$archive"
