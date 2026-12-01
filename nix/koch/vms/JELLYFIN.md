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
`/data/media` (for example, `/data/media/movies`). The guest sees the existing
Btrfs media subvolume read-only. Put media there on Koch or via its existing
NFS export. Keep files readable and directories traversable by `alex:users`;
Jellyfin uses the `users` group in the guest. Leave metadata writing to media
folders disabled, and use scheduled or manual library scans rather than relying
on filesystem change notifications across the VM share.

Jellyfin's database, metadata, and transcode cache are inside the sparse guest
disk at `/data/state-store/vm/jellyfin/disk.qcow2` on Koch's Btrfs pool. Neither
that live disk nor the media share is included in the VM offsite backup job.
Use Jellyfin's built-in backup for application state and keep a copy off-host.
Transcoding is CPU-only; no GPU is passed to the guest.

To check the VM from Koch:

```sh
journalctl -u koch-vm-jellyfin -b
curl -fsS http://127.0.0.1:8096/health
```
