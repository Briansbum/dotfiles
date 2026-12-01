# The library is a read-only host share. SQLite, metadata and the transcode
# cache stay on the guest disk, backed by Koch's Btrfs /data/state-store.
{ inputs }:

import ./mk-service-vm.nix {
  inherit inputs;
  name = "jellyfin";
  modules = [
    {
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

      virtualisation.sharedDirectories.media = {
        source = "/data/media";
        target = "/data/media";
        writable = false;
      };
      systemd.services.jellyfin.unitConfig.RequiresMountsFor = [ "/data/media" ];
    }
  ];
}
