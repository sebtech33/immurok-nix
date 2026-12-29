{ config, pkgs, lib, ... }:

let
  cfg = config.services.immurok;

  releasePins = builtins.fromJSON (builtins.readFile ../release-pins.json);
  releases = releasePins.versions;
  requestedVersion =
    if cfg.version == null then
      (if cfg.beta then releasePins.latestBeta else releasePins.latestStable)
    else
      lib.removePrefix "v" cfg.version;
  versionIsPinned = builtins.hasAttr requestedVersion releases;
  selectedVersion = if versionIsPinned then requestedVersion else releasePins.latestStable;
  selectedRelease = releases.${selectedVersion};
  guiSupported = lib.versionAtLeast selectedVersion "0.9.1";

  pythonEnv = pkgs.python3.withPackages (ps: [
    ps.dbus-fast
  ]);

  immurokPkg = pkgs.rustPlatform.buildRustPackage rec {
    pname = "immurok";
    version = selectedVersion;

    src = pkgs.fetchFromGitHub {
      owner = "immurok";
      repo = "app-linux-rs";
      rev = selectedRelease.tag;
      hash = selectedRelease.srcHash;
    };

    cargoHash = selectedRelease.cargoHash;
    doCheck = false;

    nativeBuildInputs = with pkgs; [
      pkg-config
      wrapGAppsHook4
    ];

    buildInputs = with pkgs; [
      dbus
      bluez
      openssl
      pam
      gtk4
      glib
      libadwaita
    ];

    postBuild = ''
      make -C pam CC=${pkgs.stdenv.cc.targetPrefix}cc
    '';

    installPhase = ''
      runHook preInstall

      mkdir -p \
        $out/bin \
        $out/libexec/immurok \
        $out/lib/security \
        $out/share/applications \
        $out/share/dbus-1/system.d \
        $out/share/dbus-1/services \
        $out/share/polkit-1/actions \
        $out/share/polkit-1/rules.d

      # Compiled Rust binaries (CLI, TUI, GUI, daemon, session agent)
      find target/${pkgs.stdenv.hostPlatform.rust.rustcTargetSpec}/release -maxdepth 1 -type f -executable \
        ! -name "*.so" ! -name "*.d" -exec install -Dm755 {} $out/bin/ \;

      # Helper scripts (kept out of default PATH unless extras.exposeHelpers is true)
      install -Dm644 scripts/ble-notify-helper.py  $out/libexec/immurok/ble-notify-helper.py
      install -Dm755 scripts/immurok-auth-dialog   $out/libexec/immurok/immurok-auth-dialog
      install -Dm755 scripts/immurok-pam-helper    $out/libexec/immurok/immurok-pam-helper

      # PAM module
      install -Dm755 pam/pam_immurok.so $out/lib/security/pam_immurok.so

      # D-Bus & Polkit integration
      if [ -f packaging/dbus/immurok.conf ]; then
        install -Dm644 packaging/dbus/immurok.conf $out/share/dbus-1/system.d/immurok.conf
      fi
      if [ -f packaging/polkit/49-immurok.rules ]; then
        install -Dm644 packaging/polkit/49-immurok.rules $out/share/polkit-1/rules.d/49-immurok.rules
      fi
      if [ -f scripts/com.immurok.pam-helper.policy.in ]; then
        sed "s|@HELPER_PATH@|$out/libexec/immurok/immurok-pam-helper|" scripts/com.immurok.pam-helper.policy.in \
          > $out/share/polkit-1/actions/com.immurok.pam-helper.policy
      fi

      # Desktop entry, D-Bus activation, and icons
      if [ -f packaging/com.immurok.Settings.desktop ]; then
        install -Dm644 packaging/com.immurok.Settings.desktop $out/share/applications/com.immurok.Settings.desktop
      fi
      if [ -f packaging/com.immurok.Settings.service ]; then
        sed "s|/usr/bin/|$out/bin/|" packaging/com.immurok.Settings.service \
          > $out/share/dbus-1/services/com.immurok.Settings.service
      fi

      for d in packaging/icons/hicolor/*/apps; do
        [ -d "$d" ] || continue
        size="$(basename "$(dirname "$d")")"
        install -Dm644 "$d/com.immurok.Settings.png" "$out/share/icons/hicolor/$size/apps/com.immurok.Settings.png"
      done

      runHook postInstall
    '';

    meta = with lib; {
      description = "Linux companion daemon, CLI/TUI, GUI, and PAM module for the immurok fingerprint key";
      homepage = "https://github.com/immurok/app-linux-rs";
      license = licenses.asl20;
      platforms = platforms.linux;
    };
  };

  # Expose only user-facing commands in PATH (never daemon or session-agent)
  cliPkg = pkgs.runCommand "immurok-cli-${immurokPkg.version}" { } ''
    mkdir -p $out/bin
    for bin in imk immurok-cli ${lib.optionalString cfg.gui "immurok-gui"}; do
      if [ -e "${immurokPkg}/bin/$bin" ]; then
        ln -s "${immurokPkg}/bin/$bin" "$out/bin/$bin"
      fi
    done
  '';

  guiDesktopPkg = pkgs.runCommand "immurok-gui-${immurokPkg.version}" { } ''
    mkdir -p $out/share/dbus-1/services
    ln -s ${immurokPkg}/share/applications $out/share/applications
    ln -s ${immurokPkg}/share/icons $out/share/icons
    ln -s ${immurokPkg}/share/dbus-1/services/com.immurok.Settings.service $out/share/dbus-1/services/com.immurok.Settings.service
  '';

  helpersPkg = pkgs.runCommand "immurok-helpers-${immurokPkg.version}" { } ''
    mkdir -p $out/bin
    ln -s ${immurokPkg}/libexec/immurok/ble-notify-helper.py $out/bin/ble-notify-helper.py
    ln -s ${immurokPkg}/libexec/immurok/immurok-auth-dialog $out/bin/immurok-auth-dialog
    ln -s ${immurokPkg}/libexec/immurok/immurok-pam-helper $out/bin/immurok-pam-helper
  '';

  # Only non-null options are written into /var/lib/immurok/settings.json
  enforcedFeatures = lib.filterAttrs (_: v: v != null) {
    unlock_sudo = cfg.features.sudo;
    unlock_polkit = cfg.features.polkit;
    unlock_screen = cfg.features.unlockScreen;
    lock_screen = cfg.features.longPressToLock;
    ssh_takeover = cfg.features.sshAgentTakeover;
  };

  applySettingsScript = pkgs.writeShellScript "immurok-apply-settings" ''
    set -euo pipefail
    settings_file="/var/lib/immurok/settings.json"
    mkdir -p /var/lib/immurok

    ${pkgs.python3}/bin/python3 - "$settings_file" '${builtins.toJSON enforcedFeatures}' <<'EOF'
  import json
  import os
  import sys

  path = sys.argv[1]
  enforced = json.loads(sys.argv[2])

  data = {}
  if os.path.exists(path):
      try:
          with open(path, "r", encoding="utf-8") as f:
              loaded = json.load(f)
              if isinstance(loaded, dict):
                  data = loaded
      except Exception:
          data = {}

  for key, val in enforced.items():
      data[key] = val

  tmp_path = path + ".tmp"
  with open(tmp_path, "w", encoding="utf-8") as f:
      json.dump(data, f, indent=2, sort_keys=True)
      f.write("\n")
  os.replace(tmp_path, path)
  EOF
    chown -R immurok:immurok /var/lib/immurok
    chmod 0600 "$settings_file"
  '';

  polkitActive = config.security.polkit.enable;
in
{
  options.services.immurok = {
    enable = lib.mkEnableOption "immurok fingerprint authentication (enables CLI/TUI and daemon; BLE requires Bluetooth, USB is charging-only)";

    beta = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Use the latest pinned GitHub pre-release instead of the latest pinned stable release. Ignored when services.immurok.version is set.";
    };

    version = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "0.9.5-beta";
      description = "Pin a specific Immurok version (with or without the leading v). Overrides beta; the version must have a source and Cargo hash pinned in this module.";
    };

    gui = lib.mkOption {
      type = lib.types.bool;
      default = guiSupported;
      description = "Enable immurok GUI integration (desktop entry, icons, D-Bus activation, and session agent).";
    };

    features = {
      sudo = lib.mkOption {
        type = lib.types.nullOr lib.types.bool;
        default = null;
        description = "Maps to unlock_sudo in /var/lib/immurok/settings.json. Set to null to manage freely in the app, or true/false to enforce.";
      };

      polkit = lib.mkOption {
        type = lib.types.nullOr lib.types.bool;
        default = null;
        description = "Maps to unlock_polkit in /var/lib/immurok/settings.json. Set to null to manage freely in the app, or true/false to enforce.";
      };

      unlockScreen = lib.mkOption {
        type = lib.types.nullOr lib.types.bool;
        default = null;
        description = "Maps to unlock_screen in /var/lib/immurok/settings.json. Set to null to manage freely in the app, or true/false to enforce.";
      };

      longPressToLock = lib.mkOption {
        type = lib.types.nullOr lib.types.bool;
        default = null;
        description = "Maps to lock_screen in /var/lib/immurok/settings.json. Set to null to manage freely in the app, or true/false to enforce.";
      };

      sshAgentTakeover = lib.mkOption {
        type = lib.types.nullOr lib.types.bool;
        default = null;
        description = "Maps to ssh_takeover in /var/lib/immurok/settings.json. Set to null to manage freely in the app, or true/false to enforce.";
      };
    };

    pam = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Enable PAM integration for immurok.";
      };

      sudo = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Install immurok PAM rule for sudo.";
      };

      polkit = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Install immurok PAM rule for polkit (polkit-1).";
      };
    };

    extras = {
      exposeHelpers = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "Expose internal helpers (ble-notify-helper.py, immurok-auth-dialog, immurok-pam-helper) in system PATH.";
      };

      daemonArgs = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        example = [ "--debug" ];
        description = "Extra CLI arguments passed to immurok-daemon.";
      };

      daemonEnvironment = lib.mkOption {
        type = lib.types.attrsOf lib.types.str;
        default = { };
        example = { RUST_LOG = "info"; };
        description = "Extra environment variables for immurok-daemon.";
      };
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = cfg.pam.enable || (!cfg.pam.sudo && !cfg.pam.polkit);
        message = "services.immurok.pam.sudo and services.immurok.pam.polkit require services.immurok.pam.enable = true.";
      }
      {
        assertion = polkitActive || (!cfg.pam.polkit && cfg.features.polkit != true);
        message = "Polkit is disabled (security.polkit.enable = false); disable services.immurok.pam.polkit and do not force services.immurok.features.polkit = true.";
      }
      {
        assertion = cfg.version == null || versionIsPinned;
        message = "services.immurok.version must match a version pinned in release-pins.json. Add that release's source and Cargo hashes before selecting it.";
      }
      {
        assertion = !cfg.gui || guiSupported;
        message = "The selected Immurok version predates GUI support; set services.immurok.gui = false.";
      }
    ];

    # immurok communicates over BLE (USB is charging-only). Default on, but allow users to turn it off.
    hardware.bluetooth.enable = lib.mkDefault true;

    # Default on for polkit auth & lock/unlock support; users can disable it (disables lock/unlock features).
    security.polkit.enable = lib.mkDefault true;

    environment.systemPackages =
      [ cliPkg ]
      ++ lib.optional cfg.gui guiDesktopPkg
      ++ lib.optional cfg.extras.exposeHelpers helpersPkg;

    services.dbus.packages = [ immurokPkg ];

    users.users.immurok = {
      isSystemUser = true;
      group = "immurok";
      home = "/var/lib/immurok";
    };
    users.groups.immurok = { };

    systemd.tmpfiles.rules = [
      "d /var/lib/immurok 0700 immurok immurok -"
      "Z /var/lib/immurok 0700 immurok immurok -"
      "d /var/log/immurok 0750 immurok immurok -"
      "Z /var/log/immurok 0750 immurok immurok -"
      "d /run/immurok 0755 immurok immurok -"
    ];

    security.polkit.extraConfig = lib.mkIf polkitActive ''
      polkit.addRule(function(action, subject) {
        if (subject.user == "immurok" &&
            action.id == "org.freedesktop.login1.lock-sessions") {
          return polkit.Result.YES;
        }
      });
    '';

    systemd.services.immurok-daemon = {
      description = "immurok BLE fingerprint authentication daemon";
      wantedBy = [ "multi-user.target" ];
      after = [ "bluetooth.target" "dbus.service" ];
      wants = [ "bluetooth.target" ];

      path = [ pythonEnv pkgs.bluez pkgs.systemd ];

      environment = {
        IMMUROK_HELPER_DIR = "${immurokPkg}/libexec/immurok";
        IMMUROK_DAEMON_ARGS = lib.escapeShellArgs cfg.extras.daemonArgs;
      } // cfg.extras.daemonEnvironment;

      serviceConfig = {
        Type = "simple";
        EnvironmentFile = "-/etc/immurok/daemon.env";
        ExecStartPre = lib.mkIf (enforcedFeatures != { }) "+${applySettingsScript}";
        ExecStart = "${immurokPkg}/bin/immurok-daemon $IMMUROK_DAEMON_ARGS";
        User = "immurok";
        Group = "immurok";

        RuntimeDirectory = "immurok";
        RuntimeDirectoryMode = "0755";
        RuntimeDirectoryPreserve = "yes";
        StateDirectory = "immurok";
        StateDirectoryMode = "0700";
        LogsDirectory = "immurok";
        LogsDirectoryMode = "0750";

        Restart = "on-failure";
        RestartSec = 5;

        NoNewPrivileges = true;
        ProtectHome = true;
        ProtectSystem = "strict";
        PrivateTmp = true;
        ProtectControlGroups = true;
        ProtectKernelModules = true;
        ProtectKernelTunables = true;
        RestrictNamespaces = true;
        RestrictRealtime = true;
        RestrictSUIDSGID = true;
        LockPersonality = true;
        RestrictAddressFamilies = [ "AF_UNIX" "AF_NETLINK" ];
      };
    };

    systemd.user.services.immurok-agent = lib.mkIf cfg.gui {
      description = "immurok user session agent";
      wantedBy = [ "graphical-session.target" ];
      partOf = [ "graphical-session.target" ];

      path = [ pkgs.libnotify ];

      serviceConfig = {
        ExecStart = "${immurokPkg}/bin/immurok-session-agent";
        Restart = "on-failure";
        RestartSec = 3;
      };
    };

    security.pam.services = lib.mkIf cfg.pam.enable (
      lib.optionalAttrs cfg.pam.sudo {
        sudo.rules.auth.immurok = {
          order = 11500;
          control = "sufficient";
          modulePath = "${immurokPkg}/lib/security/pam_immurok.so";
        };
      }
      // lib.optionalAttrs (cfg.pam.polkit && polkitActive) {
        polkit-1.rules.auth.immurok = {
          order = 11500;
          control = "sufficient";
          modulePath = "${immurokPkg}/lib/security/pam_immurok.so";
        };
      }
    );
  };
}
