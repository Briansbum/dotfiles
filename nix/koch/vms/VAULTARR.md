# Vaultarr on Koch

Vaultarr runs in the `koch-vaultarr` QEMU guest. Koch forwards only
`127.0.0.1:2583` to it; use `https://vaultarr.koch.brians.skin` via the tailnet.
Create the first Vaultarr administrator promptly, then enter any provider keys
in Vaultarr's settings.

## Build and stage the image before deploying

Download the pinned revision's `.tar.gz` from the private code host in a
signed-in browser. The revision and expected SHA-256 are in
[`vaultarr-settings.nix`](vaultarr-settings.nix). For the current revision:

<https://code.jamey.stream/jamey/vaultarr/archive/3d95e672ca44e966ead67a1824d92703397b184e.tar.gz>

On Mandelbrot, from the dotfiles root, build and stage with:

```bash
bash nix/koch/vms/build-vaultarr-image.sh
bash nix/koch/vms/stage-vaultarr-image.sh
```

The build defaults to `~/devel/vaultarr-source-<revision>.tar.gz` and writes
`vaultarr-<imageTag>.tar.gz` under `~/devel/vaultarr-images`. You can also pass
`SOURCE.tar.gz OUTPUT_DIRECTORY` explicitly. Run the builder with a Docker
socket you can access (`DOCKER_HOST` for rootless Docker). It verifies the
upstream archive and applies the local patches to a temporary copy.
`vaultarr-jellyfin-auth.patch` uses the standard `Authorization` header for
Jellyfin 12 without changing Emby auth. `vaultarr-download-now.patch` adds
on-demand local downloads. The upstream working tree is not modified.

The staging script verifies Mandelbrot's `/mnt/state-store` is Koch's NFS
export, then checks and publishes the archive to
`/data/state-store/vm/vaultarr/images` without overwriting an existing build.
Pass the image output directory as its first argument if you changed it.

**Stage before deploying Koch.** The guest loads the selected image by
`imageTag` and never pulls from a registry. When changing the source, update the
revision and source hash together. Bump the `imageTag` suffix when changing the
local patch so the running guest doesn't reuse a cached image. On first boot check
`journalctl -u koch-vm-vaultarr` and `curl -fsS http://127.0.0.1:2583/health`
on Koch, then verify TLS and password login over the tailnet.

## Media disk and offline playback

The VM keeps SQLite and application state on its existing `disk.qcow2`.
Only `/media/.cache` uses a separate sparse 1 TiB disk at
`/data/state-store/vm/vaultarr/media.ext4` on Koch's Btrfs pool. The dedicated
ext4 filesystem supports sparse files and hole punching, and lets Vaultarr
see the right capacity. The container won't start until this disk is mounted.

The new cache starts empty. Nothing is copied from the old cache; it stays
unused under `/var/lib/vaultarr/media/.cache` in the guest. The release clears
stale cache counters without changing library entries, acquisition state or
symlinks. Check `df -h /media/.cache` in the guest before cleaning up the old
cache. Both the container and the guest still use `/media`, so Jellyfin paths
don't change. A
password-protected, read-only WebDAV service forwards only to Koch's loopback
port `2584` and serves `movies` and `shows` to the Jellyfin guest. It does not
export the raw cache or the database, and the library is not exported over NFS.

After deploying, enable **Settings → Disk cache** and set **Cache limit (GB)**
to **768** (Vaultarr treats this as GiB). This makes a 66.3 GiB movie eligible
for full prefetch. On a library title page, use **Download now** for a movie or
individual episode, **Download season** for the selected season, or **Download
whole show**. Bulk requests cover the episodes currently in the library's
acquisition scope; they don't change what Vaultarr searches for or subscribe
to future episodes. Already-queued and fully cached files aren't queued again.

Requests wait for the source to be ready and go ahead of ordinary background
prefetch as slots open up. Playback, provider limits, and cache space still
come first. Check for **On disk** before counting on offline playback: Jellyfin
can list a title early and cached files aren't pinned against eviction. Watch
free space on the host Btrfs pool too; the sparse image grows as files are written.

## Backups

The guest takes an online SQLite snapshot and stages it with the generated
session signing key under `/data/backups/vms/vaultarr` on Koch. The regular
VM Restic job ships the completed archive; the media tree and rebuildable
caches are intentionally excluded. To restore, stop `docker-vaultarr` in
an offline/recovery guest, extract `snapshot.tar.gz` into an empty guest
`/var/lib/vaultarr/data`, set the files to UID/GID `2000:2000` and mode `0600`,
and start the container so it can rebuild its caches.
