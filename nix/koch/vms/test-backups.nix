# nix eval --impure --json --expr '
#   let f = builtins.getFlake (toString ./.);
#   in import ./nix/koch/vms/test-backups.nix { flake = f; }'
{ flake }:
let
  inherit (flake.inputs.nixpkgs) lib;
  systems = flake.nixosConfigurations;
  grocy = systems.koch-grocy.config;
  syncthing = systems.koch-syncthing.config;
  vaultarr = systems.koch-vaultarr.config;
  disabled = (systems.koch-grocy.extendModules {
    modules = [ { koch-vm.backup.enable = false; } ];
  }).config;
  host = (systems.koch.extendModules {
    modules = [ {
      koch-vm-backups = {
        enable = true;
        repository = lib.mkForce "/tmp/koch-test-repository";
        passwordFile = lib.mkForce "/run/koch-test-password";
      };
    } ];
  }).config;
  invalid = (systems.koch.extendModules {
    modules = [ {
      koch-vm-backups.enable = true;
      koch-vm-backups.passwordFile = lib.mkForce null;
    } ];
  }).config;
  jobs = host.services.restic.backups;
  invalidPaths = (systems.koch-grocy.extendModules {
    modules = [ { koch-vm.backup.paths = lib.mkForce [ "/" ]; } ];
  }).config;
  newVm = import ./mk-service-vm.nix {
    inputs = flake.inputs;
    name = "backup-test";
  };
  tests = {
    defaultEnabled = newVm.config.koch-vm.backup.enable;
    defaultMount = newVm.config.virtualisation.sharedDirectories.application-backup.target == "/var/backups/application";
    grocyStaging = grocy.virtualisation.sharedDirectories.application-backup.source == "/data/backups/vms/grocy";
    grocyProducer = builtins.hasAttr "grocy-backup" grocy.systemd.timers;
    grocyGracefulStop = grocy.systemd.services.phpfpm-grocy.serviceConfig.KillSignal == "SIGQUIT"
      && grocy.systemd.services.phpfpm-grocy.serviceConfig.KillMode == "mixed"
      && grocy.systemd.services.phpfpm-grocy.serviceConfig.TimeoutStopSec == "5min";
    grocyBackupTimeout = grocy.systemd.services.grocy-backup.serviceConfig.TimeoutStartSec == "30min";
    directPaths = syncthing.koch-vm.backup.paths == [ "/data/synchspace" ];
    syncthingRequirements = syncthing.koch-vm.backup.requiredMounts == [ "/data" ]
      && syncthing.koch-vm.backup.requiredPaths == [ "/data/synchspace/notes" ];
    grocyMountRequirement = grocy.koch-vm.backup.requiredMounts == [ "/data" ];
    noDirectMount = !(syncthing.virtualisation.sharedDirectories ? application-backup);
    noDirectMarker = syncthing.koch-vm.backup.freshnessFile == null;
    disabledMount = !(disabled.virtualisation.sharedDirectories ? application-backup);
    disabledProducer = !(disabled.systemd.timers ? grocy-backup);
    vaultarrStaging = vaultarr.virtualisation.sharedDirectories.application-backup.source == "/data/backups/vms/vaultarr"
      && vaultarr.systemd.timers ? vaultarr-backup;
    vaultarrStateOnPool = host.fileSystems."/data/state-store".fsType == "btrfs"
      && host.systemd.services.koch-vm-vaultarr.environment.NIX_DISK_IMAGE == "/data/state-store/vm/vaultarr/disk.qcow2"
      && builtins.elem "/data/state-store" host.systemd.services.koch-vm-vaultarr.unitConfig.RequiresMountsFor;
    vaultarrMediaDiskOnPool = lib.any
      (drive: drive.file == "/data/state-store/vm/vaultarr/media.ext4"
        && drive.deviceExtraOpts.serial == "vaultarr-media"
        && drive.driveExtraOpts.discard == "unmap")
      vaultarr.virtualisation.qemu.drives
      && vaultarr.fileSystems."/mnt/vaultarr-media".device == "/dev/disk/by-id/virtio-vaultarr-media"
      && builtins.elem "/mnt/vaultarr-media" vaultarr.systemd.services.vaultarr-media-bind.unitConfig.RequiresMountsFor
      && builtins.elem "vaultarr-media-bind.service" vaultarr.systemd.services.docker-vaultarr.requires
      && vaultarr.koch-vm.backup.paths == [ "/data/backups/vms/vaultarr" ];
    vaultarrLocalImage = let share = vaultarr.virtualisation.sharedDirectories.vaultarr-images;
      in share.source == "/data/state-store/vm/vaultarr/images"
        && !share.writable
        && vaultarr.virtualisation.oci-containers.containers.vaultarr.pull == "never"
        && builtins.elem share.target vaultarr.systemd.services.docker-vaultarr.unitConfig.RequiresMountsFor;
    jobs = builtins.attrNames jobs == [ "koch-vm-grocy" "koch-vm-syncthing" "koch-vm-vaultarr" ];
    noPrune = lib.all (job: job.pruneOpts == [ ] && !job.initialize) (builtins.attrValues jobs);
    productionTransport = systems.koch.config.koch-vm-backups.enable
      && systems.koch.config.koch-vm-backups.repository == "b2:koch-vm-backups:koch-vms"
      && systems.koch.config.koch-vm-backups.passwordFile
        == systems.koch.config.sops.secrets.vm_backup_password.path;
    genericB2Secrets = host.sops.secrets ? b2_account_id
      && host.sops.secrets ? b2_application_key
      && !(host.sops.secrets ? b2_photos_account_id)
      && !(host.sops.secrets ? b2_photos_application_key);
    b2EnvironmentTemplate = host.sops.templates."b2-backup-environment".mode == "0400"
      && host.sops.templates."b2-backup-environment".owner == "root"
      && lib.hasInfix "B2_ACCOUNT_ID=${host.sops.placeholder.b2_account_id}"
        host.sops.templates."b2-backup-environment".content
      && lib.hasInfix "B2_ACCOUNT_KEY=${host.sops.placeholder.b2_application_key}"
        host.sops.templates."b2-backup-environment".content;
    sharedB2Transport = lib.all
      (job: job.environmentFile == host.sops.templates."b2-backup-environment".path)
      (builtins.attrValues jobs);
    missingSecretsRejected = lib.any (a: !a.assertion) invalid.assertions;
    rootSourceRejected = lib.any (a: !a.assertion) invalidPaths.assertions;
    validHost = lib.all (a: a.assertion) host.assertions;
    validGuests = lib.all (a: a.assertion) (grocy.assertions ++ vaultarr.assertions);
    renderedTransport = lib.hasInfix "restic" host.systemd.units."restic-backups-koch-vm-grocy.service".text;
  };
in
assert lib.assertMsg (lib.all (x: x) (builtins.attrValues tests)) "VM backup interface tests failed";
tests
