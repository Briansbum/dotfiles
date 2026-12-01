# Jellyfin on Koch

Jellyfin runs in the `koch-jellyfin` QEMU guest. Traefik serves
<https://jellyfin.koch.brians.skin> on the tailnet; the guest's HTTP port is
forwarded only to Koch's `127.0.0.1:8096`.

Deploy Koch, not the guest. From an x86_64 Linux machine with SSH and sudo
access to Koch, run from the repository root:

```sh
nixos-rebuild switch --flake path:.#koch --target-host alex@koch \
  --sudo --ask-elevate-password --no-reexec
```

Open the URL to create the admin account and add libraries using paths under
`/data/media` (for example, `/data/media/movies`) and `/data/photos`. The guest
sees both Btrfs subvolumes read-only, at the same paths as on Koch. For photos,
select specific folders of originals, not the entire Immich data directory
(which also contains generated files and database backups). Put files there
on Koch or via the existing NFS exports. Keep files readable and directories
traversable by `alex:users`; Jellyfin uses the `users` group in the guest. Leave metadata writing to media
folders disabled, and use scheduled or manual library scans rather than relying
on filesystem change notifications across the VM share.

Jellyfin's database, metadata, and transcode cache are inside the sparse guest
disk at `/data/state-store/vm/jellyfin/disk.qcow2` on Koch's Btrfs pool. Neither
that live disk nor the media share is included in the VM offsite backup job.
Use Jellyfin's built-in backup for application state and keep a copy off-host.
Transcoding is CPU-only; no GPU is passed to the guest.

## Vaultarr libraries and Webhook

After deploying Koch, go to **Dashboard → Libraries → Add Media Library** in
Jellyfin. Add a **Movies** library at `/media/movies` and a **Shows** library
at `/media/shows`. Use the individual folders rather than `/media` itself.
The `/media` prefix matches Vaultarr's absolute paths for targeted refreshes;
it is separate from Koch's local-media share at `/data/media`. If you already
added libraries under `/mnt/vaultarr`, update their folder paths.

The Jellyfin guest mounts the library read-only over authenticated WebDAV;
Vaultarr resolves the symlinks on its own VM, where its FUSE mount is available.
Koch forwards the WebDAV port on loopback only. The raw cache and app database
are not exported. Vaultarr must have a working FUSE mount and some titles
available before testing playback.

Turn off real-time monitoring, chapter image extraction, and trickplay for
these libraries. Jellyfin's web UI only shows **Enable LUFS scan** for Music
libraries, even though Vaultarr checks the underlying flag on all libraries.
Let Vaultarr trigger targeted refreshes once it is connected to Jellyfin.

The official **Webhook** plugin is installed by Nix at service startup. Its
destination and events are not configured automatically. Set those in
Jellyfin's **Dashboard → Plugins → Webhook**. For Vaultarr, use **Configure**
in Vaultarr's Jellyfin connection settings after supplying a Jellyfin API key.

To check the services from Koch:

```sh
journalctl -u koch-vm-vaultarr -u koch-vm-jellyfin -b
curl -fsS http://127.0.0.1:8096/health
```
