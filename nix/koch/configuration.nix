# System configuration for koch (NAS)
#
# Services: Immich, Jellyfin, Grocy, Tailscale, NFS, SMART, btrfs scrub, B2 backups, Grafana Alloy, GoClaw
# No GUI — headless server managed via SSH and Tailscale

{
  config,
  pkgs,
  inputs,
  lib,
  ...
}:

let
  vaultarr = import ./vms/vaultarr-settings.nix;
  # VM flakes expose Alloy fragments through koch-vm.monitoring.partials.
  # Discover koch-* configurations rather than maintaining a second registry.
  serviceVmNames = lib.filter (lib.hasPrefix "koch-") (builtins.attrNames inputs.self.nixosConfigurations);
  serviceVmConfig = name: inputs.self.nixosConfigurations.${name}.config;
  serviceVmMonitoringPartials = lib.concatMap
    (name: (serviceVmConfig name).koch-vm.monitoring.partials)
    serviceVmNames;
in
{
  nix.settings = {
    experimental-features = [
      "nix-command"
      "flakes"
    ];
    trusted-users = [
      "root"
      "alex"
    ];
  };

  security.sudo.enable = true;
  nixpkgs.config.allowUnfree = true;

  networking.hostName = "koch";
  time.timeZone = "Europe/London";
  environment.variables.EDITOR = "nvim";

  # sops values show up at /run/secrets/
  sops.defaultSopsFile = ./secrets.yaml;
  sops.age.keyFile = "/var/lib/sops-nix/keys.txt";

  # ---------------------------------------------------------------------------
  # Users
  # ---------------------------------------------------------------------------

  users.users.alex = {
    uid = 1000;
    isNormalUser = true;
    description = "Alex";
    extraGroups = [
      "wheel"
      "syncthing"
    ];
    openssh = {
      authorizedKeys.keyFiles = [ ../common/alex-yubikey.pub ];
    };
  };

  # ---------------------------------------------------------------------------
  # Shell — bash redirects to fish (same pattern as mandelbrot)
  # ---------------------------------------------------------------------------

  programs.bash.interactiveShellInit = ''
    if [[ $(${pkgs.procps}/bin/ps --no-header --pid=$PPID --format=comm) != "fish" && -z ''${BASH_EXECUTION_STRING} ]]
    then
      shopt -q login_shell && LOGIN_OPTION='--login' || LOGIN_OPTION=""
      exec ${pkgs.fish}/bin/fish $LOGIN_OPTION
    fi
  '';

  # ---------------------------------------------------------------------------
  # Core services
  # ---------------------------------------------------------------------------

  # Auto-login on tty1 — headless server, physical access implies trust
  services.getty.autologinUser = "alex";

  services.openssh = {
    enable = true;
    settings = {
      PasswordAuthentication = false;
      PermitRootLogin = "no";
      KbdInteractiveAuthentication = false;
    };
  };

  services.tailscale = {
    enable = true;
    permitCertUid = "traefik";
  };
  services.tailscaleServe = {
    traefik = {
      localPort = 443;
      tsPort = 443;
      tcp = true;
      afterService = "traefik";
    };
  };
  services.resolved.enable = true;
  services.avahi.enable = true;

  # Only the two media guests receive this credential via read-only shares.
  systemd.services.koch-vaultarr-library-credential = {
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      User = "alex";
      Group = "users";
      StateDirectory = baseNameOf vaultarr.library.credentialDirectory;
      StateDirectoryMode = "0700";
      UMask = "0077";
    };
    script = ''
      cd "$STATE_DIRECTORY"
      if [ ! -s password ]; then
        tmp=$(mktemp ./password.XXXXXXXX)
        trap 'rm -f "$tmp"' EXIT
        ${pkgs.openssl}/bin/openssl rand -hex 32 > "$tmp"
        mv "$tmp" password
      fi
    '';
  };
  # Keep the VM disks and library sources on the mounted Btrfs volumes.
  systemd.services.koch-vm-vaultarr = {
    requires = [ "koch-vaultarr-library-credential.service" ];
    after = [ "koch-vaultarr-library-credential.service" ];
    unitConfig.RequiresMountsFor = [ "/data/state-store" ];
    serviceConfig.ExecStartPre = [
      (pkgs.writeShellScript "prepare-vaultarr-media-disk" ''
        set -eu
        disk=${lib.escapeShellArg vaultarr.mediaDisk}
        if ! test -e "$disk"; then
          tmp=$(mktemp -- "$disk.XXXXXXXX")
          trap 'rm -f -- "$tmp"' EXIT
          truncate -s ${lib.escapeShellArg vaultarr.mediaDiskSize} "$tmp"
          ${pkgs.e2fsprogs}/bin/mkfs.ext4 -F -T largefile -m 0 -E nodiscard "$tmp"
          ln -T -- "$tmp" "$disk"
        fi
      '')
    ];
  };
  systemd.services.koch-vm-jellyfin = {
    requires = [ "koch-vaultarr-library-credential.service" ];
    after = [ "koch-vaultarr-library-credential.service" ];
    unitConfig.RequiresMountsFor = [ "/data/state-store" "/data/media" "/data/photos" ];
  };

  # ---------------------------------------------------------------------------
  # DNSControl - a oneshot used by services that have names to run dnscontrol
  # ---------------------------------------------------------------------------

  sops.secrets."dnscontrol_creds_json" = { };

  systemd.services.dnscontrol =
    let
      dnsConfig = pkgs.writeText "dnsconfig.js" ''
        var REG_NONE = NewRegistrar("none");
        var DSP_DESEC = NewDnsProvider("desec");

        D("brians.skin", REG_NONE, DnsProvider(DSP_DESEC), NO_PURGE,
          A("immich.koch", "100.113.219.76"),
          A("jellyfin.koch", "100.113.219.76"),
          A("grocy.koch", "100.113.219.76"),
          A("chorcy.koch", "100.113.219.76"),
          A("${lib.removeSuffix ".brians.skin" vaultarr.domain}", "100.113.219.76"),
          A("git.koch", "100.113.219.76"),
        );
      '';
    in
    {
      description = "Runs dnscontrol push";
      wantedBy = [ "multi-user.target" ];
      after = [ "network-online.target" ];
      wants = [ "network-online.target" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = pkgs.writeShellScript "dnscontrol-push" ''
          	${pkgs.dnscontrol}/bin/dnscontrol push \
          	  --creds ${config.sops.secrets.dnscontrol_creds_json.path} \
                    --config ${dnsConfig};
        '';
      };
    };

  # ---------------------------------------------------------------------------
  # Traefik — reverse proxy with Tailscale TLS
  # Immich is the default service, Grocy under /grocy
  # ---------------------------------------------------------------------------

  sops.secrets."desec_token" = { };

  services.traefik = {
    enable = true;
    environmentFiles = [ config.sops.secrets.desec_token.path ];
    staticConfigOptions = {
      entryPoints.web = {
        address = ":80";
        http.redirections.entryPoint = {
          to = "websecure";
          scheme = "https";
        };
      };
      entryPoints.websecure = {
        address = "localhost:443";
        http.tls.certResolver = "desec";
      };
      certificatesResolvers.tailscale.tailscale = { };
      certificatesResolvers.desec.acme = {
        email = "freestone.alex@gmail.com";
        storage = "/var/lib/traefik/acme.json";
        dnsChallenge = {
          provider = "desec";
          resolvers = [
            "ns1.desec.io:53"
            "ns2.desec.org:53"
          ];
          delayBeforeCheck = "30s";
        };
      };
    };
    dynamicConfigOptions.http = {
      routers = {
        chorcy = {
          rule = "Host(`chorcy.koch.brians.skin`)";
          service = "chorcy";
          tls.certResolver = "desec";
        };
        grocy = {
          rule = "Host(`grocy.koch.brians.skin`)";
          service = "grocy";
          tls.certResolver = "desec";
        };
        vaultarr = {
          rule = "Host(`${vaultarr.domain}`)";
          entryPoints = [ "websecure" ];
          service = "vaultarr";
          tls.certResolver = "desec";
        };
        jellyfin = {
          rule = "Host(`jellyfin.koch.brians.skin`)";
          entryPoints = [ "websecure" ];
          service = "jellyfin";
          tls.certResolver = "desec";
        };
        immich = {
          rule = "Host(`immich.koch.brians.skin`)";
          service = "immich";
          tls.certResolver = "desec";
        };
      };
      services = {
        immich.loadBalancer.servers = [ { url = "http://localhost:2283"; } ];
        jellyfin.loadBalancer.servers = [ { url = "http://127.0.0.1:8096"; } ];
        grocy.loadBalancer.servers = [ { url = "http://localhost:2383"; } ];
        chorcy.loadBalancer.servers = [ { url = "http://localhost:2483"; } ];
        vaultarr.loadBalancer.servers = [ { url = "http://127.0.0.1:${toString vaultarr.hostPort}"; } ];
      };
    };
  };

  # ---------------------------------------------------------------------------
  # NIC tuning — disable offloading on e1000e
  # The e1000e driver misbehaves with offloading enabled; this matches the
  # Proxmox workaround: ethtool -K eno1 tso off gso off gro off tx off rx off
  # ---------------------------------------------------------------------------

  systemd.services.nic-tuning = {
    description = "Disable offloading on e1000e NIC";
    wantedBy = [ "multi-user.target" ];
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = pkgs.writeShellScript "nic-tuning" ''
        IFACE=$(${pkgs.iproute2}/bin/ip -o link show | ${pkgs.gawk}/bin/awk -F': ' '/state UP/{print $2; exit}')
        if [ -n "$IFACE" ]; then
          ${pkgs.ethtool}/bin/ethtool -K "$IFACE" tso off gso off gro off tx off rx off || true
        fi
      '';
    };
  };

  # ---------------------------------------------------------------------------
  # Storage health
  # ---------------------------------------------------------------------------

  services.smartd = {
    enable = true;
    autodetect = true;
    # Short self-test daily at 2am, long self-test Sundays at 3am
    defaults.monitored = "-a -o on -S on -s (S/../.././02|L/../../7/03)";
  };

  services.btrfs.autoScrub = {
    enable = true;
    interval = "monthly";
    fileSystems = [
      "/"
      "/data"
    ];
  };

  # ---------------------------------------------------------------------------
  # NFS server
  # ---------------------------------------------------------------------------

  services.nfs.server = {
    enable = true;
    exports = ''
      /data/photos         192.168.1.0/24(rw,sync,no_subtree_check,all_squash,anonuid=1000,anongid=100)
      /data/state-store    192.168.1.0/24(rw,sync,no_subtree_check,all_squash,anonuid=1000,anongid=100)
      /data/media          192.168.1.0/24(rw,sync,no_subtree_check,no_root_squash)
    '';
  };

  # Everything under /data is owned by alex: NFS squashes to uid 1000 and the
  # service VMs run writers as uid 1000 through virtiofs (see vms/).
  users.groups.syncthing = { };
  systemd.tmpfiles.rules = [
    # /data must be root-owned or tmpfiles refuses to descend ("unsafe path transition")
    "d /data               0755 root   root      -"
    "d /data/synchspace    2775 alex   syncthing -"
    "d /data/synchspace/.stfolder 2775 alex syncthing -"
    "d /data/photos        0755 alex   users     -"
    "d /data/photos/immich 0750 alex   users     -"
    "Z /data/photos/immich 0750 alex   users     -"
    "d /data/grocy/data    0750 alex   users     -"
    "Z /data/grocy/data    0750 alex   users     -"
    "d /data/state-store   0755 alex   users  -"
    "d /data/media         0755 alex   users  -"
    "d ${vaultarr.imageDirectory} 0700 alex users -"
  ];

  # ---------------------------------------------------------------------------
  # B2 backups via rclone
  #
  # One-way photos copy; remote-only objects are retained.
  # B2 credentials provided by sops-nix at /run/secrets/.
  # ---------------------------------------------------------------------------

  sops.secrets."b2_account_id" = { };
  sops.secrets."b2_application_key" = { };

  # Render storage credentials at runtime, never into the Nix store or argv.
  # Shared B2 credentials authenticate transport; restic uses a separate,
  # independently protected repository encryption password.
  sops.templates."b2-backup-environment" = {
    owner = "root";
    mode = "0400";
    content = ''
      B2_ACCOUNT_ID=${config.sops.placeholder.b2_account_id}
      B2_ACCOUNT_KEY=${config.sops.placeholder.b2_application_key}
    '';
  };
  sops.secrets."vm_backup_password" = { };
  koch-vm-backups = {
    enable = true;
    repository = "b2:koch-vm-backups:koch-vms";
    passwordFile = config.sops.secrets."vm_backup_password".path;
    environmentFile = config.sops.templates."b2-backup-environment".path;
  };

  systemd.services.rclone-photos = {
    description = "Push photos to Backblaze B2";
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];
    serviceConfig = {
      Type = "oneshot";
      ExecStart = pkgs.writeShellScript "rclone-photos-sync" ''
        set -eu
        RCLONE_B2_ACCOUNT=$(cat /run/secrets/b2_account_id)
        RCLONE_B2_KEY=$(cat /run/secrets/b2_application_key)
        export RCLONE_B2_ACCOUNT RCLONE_B2_KEY
        RCLONE="${pkgs.rclone}/bin/rclone"
        # --no-traverse: skip listing the remote bucket on each run, avoiding
        # Class C (list) API charges. Safe here because the photo archive is
        # append-only — new files are added daily to a large existing collection.
        OPTS="--config /dev/null --no-traverse --transfers 4 --log-level INFO --log-file /var/log/rclone-photos.log"
        REMOTE=":b2:truenas-photos-pool"

        # Exclude Immich's auto-generated derivatives — regeneratable from
        # originals and not worth the storage or transfer cost.
        $RCLONE copy /data/photos "$REMOTE" $OPTS \
          --exclude "immich/thumbs/**" \
          --exclude "immich/encoded-video/**" \
          --exclude "immich/profile/**"
      '';
    };
  };

  systemd.timers.rclone-photos = {
    description = "Daily photos backup to B2";
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnCalendar = "daily";
      Persistent = true;
      RandomizedDelaySec = "5m";
    };
  };

  # ---------------------------------------------------------------------------
  # Grafana Alloy — system metrics + journal logs -> Grafana Cloud
  # Also accepts OTLP from local services (Immich, microvms, etc.)
  # ---------------------------------------------------------------------------

  services.alloy-host = {
    enable = true;
    configFile = ./alloy-config.alloy;
    # Each service VM declares its own Alloy fragments through
    # koch-vm.monitoring.partials. They are rendered after the base config.
    configPartials = serviceVmMonitoringPartials;
  };

  sops.secrets."immich_alloy_pg_password" = { };
  sops.templates."immich-alloy-dsn" = {
    owner = "alloy";
    restartUnits = [ "alloy.service" ];
    content = "postgresql://alloy:${config.sops.placeholder.immich_alloy_pg_password}@127.0.0.1:5432/immich?sslmode=disable";
  };

  # ---------------------------------------------------------------------------
  # Firewall
  # ---------------------------------------------------------------------------

  networking.nftables.enable = true;
  networking.firewall.allowedTCPPorts = [
    22 # SSH
    80 # Traefik (HTTP -> HTTPS redirect)
    443 # Traefik (HTTPS)
    8080 # Traefik dashboard
    2049 # NFS
    4317 # OTLP gRPC (Alloy receiver for local services)
    4318 # OTLP HTTP (Alloy receiver for local services)
  ];

  # ---------------------------------------------------------------------------
  # System packages
  # ---------------------------------------------------------------------------

  environment.systemPackages = with pkgs; [
    age
    sops
    vim
    wget
    htop
    rclone
    smartmontools
    btrfs-progs
    ethtool
    lshw
    tmux
    dnscontrol
    zmx
  ];

  # ---------------------------------------------------------------------------
  # State version — do NOT change after initial install
  # ---------------------------------------------------------------------------

  system.stateVersion = "24.11";
}
