rec {
  domain = "vaultarr.koch.brians.skin";
  hostPort = 2583;
  library = {
    port = 2584;
    credentialDirectory = "/var/lib/koch-vaultarr-library";
    credentialMount = "/mnt/vaultarr-library-credential";
  };
  imageDirectory = "/data/state-store/vm/vaultarr/images";
  mediaDisk = "/data/state-store/vm/vaultarr/media.ext4";
  mediaDiskSize = "1T";
  revision = "e990b39ca430ecadec2b2b663e62d225eaf5ae30";
  sourceBranch = "koch-incoming";
  imageTag = revision;
}
