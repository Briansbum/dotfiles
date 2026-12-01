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
  revision = "3d95e672ca44e966ead67a1824d92703397b184e";
  imageTag = "${revision}-jellyfin-auth1-download-now1";
  sourceSha256 = "1cd10dfbff8a6d1163d322b2fad72bc5412c3448667a888c4e9cffe6f36e952d";
}
