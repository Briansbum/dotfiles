# Media and photos are read-only host shares. SQLite, metadata and the transcode
# cache stay on the guest disk, backed by Koch's Btrfs /data/state-store.
{ inputs }:

import ./mk-service-vm.nix {
  inherit inputs;
  name = "jellyfin";
  modules = [
    ({ config, lib, pkgs, ... }:
    let
      inherit (import ./vaultarr-settings.nix) library;
      rclone = lib.getExe pkgs.rclone;
      webhookVersion = "22.0.0.0"; # Official build targeting Jellyfin 12.x.
      webhookZip = pkgs.fetchurl {
        url = "https://repo.jellyfin.org/files/plugin/webhook/webhook_${webhookVersion}.zip";
        hash = "sha256-BdLMYKPHAhY71M24eCjyPyWXxEmkl92E3gWVQWNjElk=";
      };
      webhook = pkgs.runCommand "jellyfin-webhook-${webhookVersion}" { nativeBuildInputs = [ pkgs.unzip ]; } ''
        unzip -q ${webhookZip} -d "$out"
      '';
    in {
      services.jellyfin = {
        enable = true;
        group = "users"; # Read group-accessible media owned by alex:users.
      };

      koch-vm = {
        # Don't send the library or a live SQLite disk to the VM backup job.
        backup.enable = false;
        memory = 4096;
        vcpus = 4;
        diskSize = 32768;
        ports = [ { guestPort = 8096; } ]; # Loopback only; Traefik fronts this.
      };

      virtualisation.sharedDirectories = {
        media = {
          source = "/data/media";
          target = "/data/media";
          writable = false;
        };
        photos = {
          source = "/data/photos";
          target = "/data/photos";
          writable = false;
        };
        library-credential = {
          source = library.credentialDirectory;
          target = library.credentialMount;
          writable = false;
        };
      };
      boot.kernelModules = [ "fuse" ];
      # Vaultarr sends absolute paths to Jellyfin for targeted refreshes.
      # Match its /media prefix without changing the separate /data/media share.
      systemd.tmpfiles.rules = [ "d /media 0755 root root -" ];
      systemd.services.vaultarr-library-mount = {
        description = "Mount Vaultarr's playable library for Jellyfin";
        wantedBy = [ "multi-user.target" ];
        after = [ "network-online.target" "systemd-tmpfiles-setup.service" ];
        wants = [ "network-online.target" ];
        unitConfig.RequiresMountsFor = [ library.credentialMount ];
        path = [ pkgs.fuse3 ];
        serviceConfig = {
          Type = "notify";
          TimeoutStartSec = "30s";
          Restart = "always";
          RestartSec = "10s";
        };
        # Run in the guest's mount namespace so Jellyfin sees the FUSE mount.
        # 10.0.2.2 is QEMU user networking's alias for the host loopback.
        script = ''
          RCLONE_WEBDAV_PASS=$(${rclone} --config /dev/null obscure - < ${library.credentialMount}/password)
          export RCLONE_WEBDAV_PASS
          exec ${rclone} mount :webdav: /media --config /dev/null \
            --webdav-url http://10.0.2.2:${toString library.port}/ --webdav-user jellyfin \
            --read-only --allow-other --dir-cache-time 30s --vfs-cache-mode off
        '';
      };
      systemd.services.jellyfin = {
        unitConfig.RequiresMountsFor = [ "/data/media" "/data/photos" ];
        preStart = ''
          pluginDir=${lib.escapeShellArg "${config.services.jellyfin.dataDir}/plugins/Webhook_${webhookVersion}"}
          install -d -m 0755 "$pluginDir"
          install -m 0644 ${webhook}/*.dll "$pluginDir"
          if [ ! -e "$pluginDir/meta.json" ]; then
            install -m 0644 ${webhook}/meta.json "$pluginDir"
          fi
        '';
      };
    })
  ];
}
