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

On an x86_64 machine with Docker and Nix, build the image and export it:

```bash
bash nix/koch/vms/build-vaultarr-image.sh /path/to/source.tar.gz ./vaultarr-images
```

Stage the resulting `vaultarr-<revision>.tar.gz` on Koch under
`/data/state-store/vm/vaultarr/images`, owned by `alex:users` (directory mode
`0700`, archive mode `0600`). If copying from another machine, copy to a
temporary filename in that directory and rename it only once the transfer
finishes. Verify `/data/state-store` is mounted before creating the directory
or copying the archive.

The guest mounts the directory read-only, loads the image when the selected
revision is not already cached, and never pulls from a registry. When updating,
change the revision and source hash together and stage the new archive before
switching Koch. Keep the previous archive for rollback. On first boot check
`journalctl -u koch-vm-vaultarr` and `curl -fsS http://127.0.0.1:2583/health`
on Koch, then verify TLS and password login over the tailnet.

## Data and backups

The guest's sparse disk is `/data/state-store/vm/vaultarr/disk.qcow2`, on
Koch's main Btrfs pool (`@state-store`). The VM requires that mount. Both
`/var/lib/vaultarr/data` (SQLite and application state) and
`/var/lib/vaultarr/media` (FUSE and media cache) are inside that disk, not on
Koch's root filesystem. The container and its guest share the `/media` mount
so the FUSE-backed library symlinks resolve inside the Vaultarr guest. A
password-protected, read-only WebDAV service forwards only to Koch's loopback
port `2584` and serves `movies` and `shows` to the Jellyfin guest. It does not
export the raw cache or the database, and the library is not exported over NFS.

The guest takes an online SQLite snapshot and stages it with the generated
session signing key under `/data/backups/vms/vaultarr` on Koch. The regular
VM Restic job ships the completed archive; the media tree and rebuildable
caches are intentionally excluded. To restore, stop `docker-vaultarr` in
an offline/recovery guest, extract `snapshot.tar.gz` into an empty guest
`/var/lib/vaultarr/data`, set the files to UID/GID `2000:2000` and mode `0600`,
and start the container so it can rebuild its caches.
