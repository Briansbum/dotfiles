#!/usr/bin/env bash
# Build and package the pinned Vaultarr source for the Koch VM.
set -euo pipefail

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
settings="$here/vaultarr-settings.nix"
revision=$(nix eval --raw --file "$settings" revision)
image_tag=$(nix eval --raw --file "$settings" imageTag)
source_branch=$(nix eval --raw --file "$settings" sourceBranch)
if (( $# > 2 )); then
  echo "Usage: bash $0 [VAULTARR_CHECKOUT [OUTPUT_DIRECTORY]]" >&2
  exit 2
fi
src=${1:-$HOME/devel/vaultarr}
out=${2:-$HOME/devel/vaultarr-images}
image="vaultarr-local:$image_tag"
archive="$out/vaultarr-$image_tag.tar.gz"

if ! git -C "$src" cat-file -e "$revision^{commit}" 2>/dev/null; then
  echo "Pinned Vaultarr commit $revision is not available in $src" >&2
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

# Build only the pinned commit, independent of the working tree and current branch.
git -C "$src" archive --format=tar "$revision" | tar --extract --directory "$work" --no-same-owner
# The Dockerfile copies these build metadata files into the release.
printf '%s\n' "$revision" > "$work/GIT_SHA"
printf '%s\n' "$source_branch" > "$work/GIT_BRANCH"
docker build --platform linux/amd64 --tag "$image" "$work"

tmp=$(mktemp -- "$out/.vaultarr-image.XXXXXXXX")
docker image save "$image" | gzip -1 > "$tmp"
# Publish only a complete archive; never clobber a previously staged build.
ln -T -- "$tmp" "$archive"
printf '%s\n' "$archive"
