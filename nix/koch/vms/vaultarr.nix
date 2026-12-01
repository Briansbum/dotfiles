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
        image = "vaultarr-local:${settings.revision}";
        imageMount = "/mnt/vaultarr-images";
        imageArchive = "${imageMount}/vaultarr-${settings.revision}.tar.gz";
        docker = "${config.virtualisation.docker.package}/bin/docker";
        backupDir = lib.escapeShellArg config.koch-vm.backup.directory;
      in
      {
        koch-vm = {
          memory = 4096;
          # Sparse disk on Koch's Btrfs pool. Leave room for the default
          # 100 GiB media cache, image layers, and temporary transcodes.
          diskSize = 262144;
          ports = [
            {
              guestPort = 4000;
              inherit (settings) hostPort;
            }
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
              "${state}/media:/media"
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
        systemd.services.docker-vaultarr = {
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
