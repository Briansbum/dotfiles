# Vaultarr — locally built OCI image in its own rootless QEMU guest.
{ inputs, settings }:
import ./mk-service-vm.nix {
  inherit inputs;
  name = "vaultarr";
  modules = [
    (
      {
        config,
        lib,
        pkgs,
        ...
      }:
      let
        state = "/var/lib/vaultarr";
        mediaMount = "/mnt/vaultarr-media";
        mediaDrive = "vaultarr-media";
        inherit (settings) library;
        image = "vaultarr-local:${settings.imageTag}";
        imageMount = "/mnt/vaultarr-images";
        imageArchive = "${imageMount}/vaultarr-${settings.imageTag}.tar.gz";
        docker = "${config.virtualisation.docker.package}/bin/docker";
        backupDir = lib.escapeShellArg config.koch-vm.backup.directory;
      in
      {
        koch-vm = {
          memory = 4096;
          # Keep the existing system disk for state, image layers and transcodes.
          diskSize = 262144;
          ports = [
            {
              guestPort = 4000;
              inherit (settings) hostPort;
            }
            { guestPort = library.port; } # Loopback on Koch, no Traefik route.
          ];
          backup.requiredMounts = [ "/data" ];
          monitoring.partials = [ ./monitoring/vaultarr.alloy ];
        };

        boot.kernelModules = [ "fuse" ];
        virtualisation.docker.enable = true;
        virtualisation.oci-containers = {
          backend = "docker";
          containers.vaultarr = {
            inherit image;
            pull = "never";
            environment = {
              DATABASE_PATH = "/data/vaultarr.db";
              MEDIA_BASE_PATH = "/media";
              # This release moves to an empty cache; forget old cache counters.
              VAULTARR_RESET_DISK_CACHE_ON_UPGRADE = "true";
              PHX_HOST = settings.domain;
              PHX_SCHEME = "https";
              PHX_SERVER = "true";
              NTFY_URL = "";
              # The app defaults to passwordless login for private IPs, which
              # includes the QEMU/Docker gateways. Disable it behind Traefik.
              ERL_AFLAGS = "-vaultarr trusted_networks []";
            };
            ports = [ "4000:4000" ];
            volumes = [
              "${state}/data:/data"
              "/media:/media:rshared"
            ];
            devices = [ "/dev/fuse:/dev/fuse" ];
            capabilities.SYS_ADMIN = true;
          };
        };

        virtualisation.sharedDirectories.vaultarr-images = {
          source = settings.imageDirectory;
          target = imageMount;
          writable = false;
        };
        virtualisation.sharedDirectories.library-credential = {
          source = library.credentialDirectory;
          target = library.credentialMount;
          writable = false;
        };

        # A block device keeps cache hole punching and guest UID/GID semantics
        # on ext4 while putting the actual storage on Koch's Btrfs pool.
        virtualisation.qemu.drives = [ {
          name = mediaDrive;
          file = lib.escapeShellArg settings.mediaDisk;
          driveExtraOpts = { format = "raw"; discard = "unmap"; werror = "report"; };
          deviceExtraOpts.serial = mediaDrive;
        } ];
        virtualisation.fileSystems.${mediaMount} = {
          device = "/dev/disk/by-id/virtio-${mediaDrive}";
          fsType = "ext4";
        };
        services.fstrim.enable = true;

        # Keep the same absolute library paths. rshared lets the container's
        # .fuse submount propagate back here for WebDAV.
        systemd.services.vaultarr-media-bind = {
          after = [ "systemd-tmpfiles-setup.service" ];
          unitConfig.RequiresMountsFor = [ mediaMount ];
          path = [ pkgs.util-linux ];
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
          };
          script = ''
            mountpoint -q ${mediaMount}
            if ! mountpoint -q /media; then
              mount --bind ${state}/media /media
              # Give /media its own peer group, separate from the underlying
              # guest filesystem, before attaching the replacement cache.
              mount --make-private /media
            fi
            if ! mountpoint -q /media/.cache; then
              install -d -m 0750 -o 2000 -g 2000 ${mediaMount}/cache /media/.cache
              mount --bind ${mediaMount}/cache /media/.cache
            fi
            mount --make-rshared /media
            # Publish both library roots even before Vaultarr has any titles.
            for dir in /media/movies /media/shows; do
              if [ ! -d "$dir" ]; then
                install -d -m 0750 -o 2000 -g 2000 "$dir"
              fi
            done
          '';
        };
        systemd.services.vaultarr-library = {
          description = "Read-only WebDAV export of Vaultarr's playable library";
          wantedBy = [ "multi-user.target" ];
          wants = [ "docker-vaultarr.service" ];
          after = [ "docker-vaultarr.service" ];
          unitConfig.RequiresMountsFor = [ library.credentialMount ];
          serviceConfig = {
            User = "vaultarr-library";
            Group = "vaultarr-media";
            LoadCredential = "password:${library.credentialMount}/password";
            InaccessiblePaths = [ "${state}/data" ];
            NoNewPrivileges = true;
            Restart = "on-failure";
            RestartSec = "10s";
          };
          script = ''
            ${pkgs.util-linux}/bin/mountpoint -q /media/.fuse
            export RCLONE_PASS="$(<"$CREDENTIALS_DIRECTORY/password")"
            exec ${lib.getExe pkgs.rclone} serve webdav /media --config /dev/null \
              --addr :${toString library.port} --user jellyfin --read-only --copy-links \
              --dir-cache-time 30s --filter '+ /movies/**' --filter '+ /shows/**' --filter '- **'
          '';
        };
        users.groups.vaultarr-media.gid = 2000;
        users.users.vaultarr-library = {
          isSystemUser = true;
          # Match the image user so even owner-only downloads can be served.
          uid = 2000;
          group = "vaultarr-media";
        };

        systemd.services.docker-vaultarr = {
          requires = [ "vaultarr-media-bind.service" ];
          after = [ "vaultarr-media-bind.service" ];
          unitConfig.RequiresMountsFor = [ imageMount ];
          serviceConfig.ExecStartPre = lib.mkBefore [
            (pkgs.writeShellScript "load-vaultarr-image" ''
              set -eu
              if ${docker} image inspect ${image} >/dev/null 2>&1; then
                exit 0
              fi
              if ! test -r ${imageArchive}; then
                echo 'Missing ${imageArchive}; build and stage it on Koch first.' >&2
                exit 1
              fi
              ${docker} image load --input ${imageArchive}
              ${docker} image inspect ${image} >/dev/null
            '')
          ];
        };
        systemd.tmpfiles.rules = [
          "d /media 0755 root root -"
          "d ${state} 0755 root root -"
          "d ${state}/data 0700 2000 2000 -"
          "d ${state}/media 0750 2000 2000 -"
        ];

        # SQLite WAL files belong on the guest disk, not on the VM share.
        # Stage an online snapshot of the application DB and session key;
        # the cache DB, downloads and generated media tree aren't backed up.
        users.users.vaultarr-backup = lib.mkIf config.koch-vm.backup.enable {
          isSystemUser = true;
          uid = 1000;
          group = "users";
        };
        systemd.services.vaultarr-backup = lib.mkIf config.koch-vm.backup.enable {
          description = "Stage a recoverable Vaultarr SQLite backup";
          unitConfig.RequiresMountsFor = [ config.koch-vm.backup.directory ];
          path = with pkgs; [
            sqlite
            gnutar
            gzip
            util-linux
          ];
          serviceConfig = {
            Type = "oneshot";
            TimeoutStartSec = "20min";
            RuntimeDirectory = "vaultarr-backup";
            UMask = "0077";
          };
          script = ''
            set -euo pipefail
            cd "$RUNTIME_DIRECTORY"
            sqlite3 -readonly ${state}/data/vaultarr.db -cmd '.timeout 30000' '.backup vaultarr.db'
            test "$(sqlite3 -readonly vaultarr.db 'PRAGMA quick_check;')" = ok
            install -m 0600 ${state}/data/secret_key_base secret_key_base
            tar -czf snapshot.tar.gz vaultarr.db secret_key_base

            # Match the owner of the rootless host share when publishing.
            runuser -u vaultarr-backup -- ${pkgs.bash}/bin/bash -euc '
              cd "$1"
              umask 077
              tmp=$(mktemp -d .backup-tmp-XXXXXXXX)
              trap "rm -rf -- \"$tmp\"" EXIT
              cat > "$tmp/snapshot.tar.gz"
              touch "$tmp/.backup-complete"
              mv -fT "$tmp/snapshot.tar.gz" snapshot.tar.gz
              mv -fT "$tmp/.backup-complete" .backup-complete
            ' _ ${backupDir} < snapshot.tar.gz
          '';
        };
        systemd.timers.vaultarr-backup = lib.mkIf config.koch-vm.backup.enable {
          wantedBy = [ "timers.target" ];
          timerConfig = {
            OnCalendar = "*-*-* 02:35:00";
            Persistent = true;
          };
        };
      }
    )
  ];
}
