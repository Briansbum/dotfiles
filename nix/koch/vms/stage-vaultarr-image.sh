#!/usr/bin/env bash
# Stage the selected image over Mandelbrot's existing Koch NFS mount.
set -euo pipefail

if (( $# > 2 )); then
  echo "Usage: bash $0 [IMAGE_DIRECTORY [KOCH_STATE_STORE_MOUNT]]" >&2
  exit 2
fi
here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
tag=$(nix eval --raw --file "$here/vaultarr-settings.nix" imageTag)
name="vaultarr-$tag.tar.gz"
archive="${1:-$HOME/devel/vaultarr-images}/$name"
mount=${2:-/mnt/state-store}

# Trigger the automount, then verify the export before writing anything.
stat -- "$mount/." >/dev/null
source=$(findmnt -rn --mountpoint "$mount" --types nfs,nfs4 -o SOURCE || true)
if [[ $source != 192.168.1.228:/data/state-store ]]; then
  echo "Not Koch's state-store NFS export: $mount ($source)" >&2
  exit 1
fi
if [[ ! -s $archive ]]; then
  echo "Build the selected image first: $archive" >&2
  exit 1
fi
gzip -t -- "$archive"
dir="$mount/vm/vaultarr/images"
dest="$dir/$name"
if [[ -e $dest ]]; then
  cmp -- "$archive" "$dest" || { echo "Refusing to overwrite $dest" >&2; exit 1; }
  printf 'Already staged: %s\n' "$dest"
  exit 0
fi

umask 077
tmp=$(mktemp -- "$dir/.upload.XXXXXXXX")
trap 'rm -f -- "$tmp"' EXIT
cp -- "$archive" "$tmp"
cmp -- "$archive" "$tmp"
# The guest sees either a complete image or no image at all.
ln -T -- "$tmp" "$dest"
printf 'Staged: %s\n' "$dest"
