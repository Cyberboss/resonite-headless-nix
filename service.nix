inputs@{
  config,
  lib,
  pkgs,
  ...
}:

let
  service-name = "resonite-headless";
  cfg = config.services.${service-name};

  depotdownloader = pkgs.depotdownloader.overrideAttrs (oldAttrs: {
    patches = (oldAttrs.patches or [ ]) ++ [
      (pkgs.fetchpatch {
        name = "add-env-var-support.patch";
        url = "https://github.com/Cyberboss/DepotDownloader/commit/0b0a47a3ace04e772ee0861c2228686fe26716bc.patch";
        hash = "sha256-CV8ttUnS2Gp7Or5K8RrDtHSVz0jp2+dmQQX6p2uHhTc=";
      })
    ];
  });

  use-vendored-harmony = true;
  rml-metadata = {
    owner = "resonite-modding-group";
    repo = "ResoniteModLoader";
    rev = "5.0.6";
    hash = "sha256-GT/ZLufjnU2u1SlKWDl1lJFKnB/67ojweBCzyuhD5zg=";
  };
  released-harmony = pkgs.fetchurl {
    url = "https://github.com/${rml-metadata.owner}/${rml-metadata.repo}/releases/download/${rml-metadata.rev}/0Harmony.dll";
    hash = "sha256-ridoMuuz5hC1CFQ8ot9obywTdTWDR/h9BYs3oUpgxvc=";
  };

  jsonFormat = pkgs.formats.json { };

  cache-directory-name = service-name;
  cache-directory = "/var/cache/${cache-directory-name}";

  resonite-data-directory = "${working-directory}/data";
  resonite-cache-directory = "${working-directory}/cache";
  runtime-directory = "${cache-directory}/depot";
  headless-directory = "${runtime-directory}/Headless";
  working-directory = "/var/run/${service-name}";
  working-manifest-directory = "${working-directory}/manifest";
  update-working-directory = "/var/run/${update-check}";
  update-manifest-directory = "${update-working-directory}/manifest";

  config-filename = "${service-name}.config.json";
  runtime-config-path = "${working-directory}/${config-filename}";

  log-directory-path = "/var/log/${service-name}";

  cmp = "${pkgs.diffutils}/bin/cmp";

  update-check = "${service-name}-update";

  mod-builds-cache-directory = "${cache-directory}/mod_sources";

  rml-build-dir = "${mod-builds-cache-directory}/${rml-hash}";

  rml-hash = builtins.hashString "sha256" "ResoniteModLoader ${cfg.rml-source} ${
    if cfg.harmony-override != null then cfg.harmony-override else "DEFAULT HARMONY"
  }";

  build-rml-mods =
    if cfg.enable-rml then
      (lib.concatStringsSep "\n" (
        [
          ''
            if [ ! -f "${rml-build-dir}/ResoniteModLoader.dll" ] || [ ! -f "${rml-build-dir}/0Harmony.dll" ]; then
              ${systemd-notify} --status="Building ResoniteModLoader..."

              SOURCE_DIR=$(mktemp -d)
              PUBLISH_DIR=$(mktemp -d)
              trap 'rm -rf "$PUBLISH_DIR" "$SOURCE_DIR"' EXIT

              cp -r ${cfg.rml-source}/. $SOURCE_DIR/
              chmod -R 777 $SOURCE_DIR
              pushd $SOURCE_DIR
              ResonitePath=${headless-directory}/ ${lib.getExe cfg.dotnet.sdk} publish -o $PUBLISH_DIR /nowarn:NETSDK1194

              rm -rf ${mod-builds-cache-directory}
              mkdir -p ${rml-build-dir}/
              mv $PUBLISH_DIR/ResoniteModLoader.dll ${rml-build-dir}/

              ${
                if cfg.harmony-override != null then
                  "cp ${cfg.harmony-override} ${rml-build-dir}/0Harmony.dll"
                else
                  "mv $PUBLISH_DIR/0Harmony.dll ${rml-build-dir}/"
              }

              popd
              rm -rf "$PUBLISH_DIR" "$SOURCE_DIR"
            fi

            cp ${rml-build-dir}/ResoniteModLoader.dll ${headless-directory}/Libraries/
            cp ${rml-build-dir}/0Harmony.dll ${headless-directory}/rml_libs/
          ''
        ]
        ++ (
          if cfg.rml-mod-sources != null then
            (map (
              mod-definition:
              let
                mod-hash = builtins.hashString "sha256" "${mod-definition.name} ${
                  if mod-definition.environment-statement != null then
                    "${mod-definition.environment-statement "ForHash"}-HASH"
                  else
                    "NULL"
                } ${mod-definition.src}";
                mod-hashed-dir = "${mod-builds-cache-directory}/${mod-hash}";
              in
              ''

                if [ ! -f "${mod-hashed-dir}/${mod-definition.name}.dll" ]; then
                  ${systemd-notify} --status="Building mod: ${mod-definition.name}..."

                  SOURCE_DIR=$(mktemp -d)
                  PUBLISH_DIR=$(mktemp -d)
                  trap 'rm -rf "$PUBLISH_DIR" "$SOURCE_DIR"' EXIT

                  cp -r ${mod-definition.src}/. $SOURCE_DIR/
                  chmod -R 777 $SOURCE_DIR
                  pushd $SOURCE_DIR
                  ${mod-definition.environment-statement headless-directory} ${
                    lib.getExe (if mod-definition.dotnet != null then mod-definition.dotnet else cfg.dotnet).sdk
                  } publish -o $PUBLISH_DIR /nowarn:NETSDK1194

                  mkdir -p ${mod-hashed-dir}
                  mv $PUBLISH_DIR/${mod-definition.name}.dll ${mod-hashed-dir}/

                  popd
                  rm -rf "$PUBLISH_DIR" "$SOURCE_DIR"
                fi

                cp ${mod-hashed-dir}/${mod-definition.name}.dll ${headless-directory}/rml_mods/
              ''
            ) cfg.rml-mod-sources)
          else
            [ ]
        )
      ))
    else
      "";

  patchelf-command = "${lib.getExe pkgs.patchelf} --set-rpath \"${pkgs.libpng}/lib:${pkgs.zlib}/lib:${pkgs.bzip2.out}/lib\"";

  download-command = "${lib.getExe depotdownloader} -app 2519830 -beta headless -dir ";

  update-check-script = pkgs.writeShellScriptBin "${update-check}.sh" ''
    set -aeuo pipefail
    echo "Sourcing ${cfg.depotdownloader-env-file}"
    source ${cfg.depotdownloader-env-file}

    set +a
    set -x
    mkdir -p ${update-manifest-directory}

    set +e
    cp -f ${runtime-directory}/manifest_* ${update-manifest-directory}/
    set -e

    find ${update-manifest-directory} -type f -exec md5sum '{}' + | LC_ALL=C sort | md5sum > ${update-working-directory}/manifest-pre.txt
    rm -rf ${update-manifest-directory}
    mkdir ${update-manifest-directory}
    ${download-command} ${update-manifest-directory} -manifest-only
    rm -rf ${update-manifest-directory}/.DepotDownloader
    find ${update-manifest-directory} -type f -exec md5sum '{}' + | LC_ALL=C sort | md5sum > ${update-working-directory}/manifest-post.txt

    if ! ${cmp} -s ${update-working-directory}/manifest-pre.txt ${update-working-directory}/manifest-post.txt; then
      echo "Manifest mismatch!"
      cat ${update-working-directory}/manifest-pre.txt
      cat ${update-working-directory}/manifest-post.txt

      echo "Restarting headless!"
      ${pkgs.systemd}/bin/systemctl restart --no-block ${service-name}
    else
      if [ -f "${force-file-path}" ]; then
        echo "No update, but force file found. Restarting headless!"
        ${pkgs.systemd}/bin/systemctl restart --no-block ${service-name}
      else
        echo "Up-to-date!"
      fi
    fi

    rm -f "${force-file-path}"
  '';

  force-file-path = "${update-working-directory}/force";
  force-update = pkgs.writeShellScriptBin "force-resonite-update" ''
    set -aeuo pipefail

    if [ "$EUID" -ne 0 ]; then
        echo "Please run as root or with sudo."
        exit 1
    fi

    mkdir -p ${update-working-directory}
    touch "${force-file-path}"
    ${pkgs.systemd}/bin/systemctl start ${update-check} 
  '';

  systemd-notify = "${pkgs.systemd}/bin/systemd-notify";

  init-script-name = "${service-name}-update-and-start.sh";
  init-script = pkgs.writeShellScriptBin init-script-name ''

    set -aeuo pipefail

    echo "Sourcing ${cfg.credentials-file}"
    source ${cfg.credentials-file}
    if [[ -z "''${RESONITE_USERNAME}" ]]; then
        echo "ERROR: RESONITE_USERNAME is required in ${cfg.credentials-file} but missing." >&2
        exit 1
    fi
    if [[ -z "''${RESONITE_PASSWORD}" ]]; then
        echo "ERROR: RESONITE_PASSWORD is required in ${cfg.credentials-file} but missing." >&2
        exit 1
    fi

    echo "Substituting config from ${config-json} to ${runtime-config-path}"
    ${lib.getExe pkgs.jq} --arg user "$RESONITE_USERNAME" --arg pass "$RESONITE_PASSWORD" '. + {loginCredential: $user, loginPassword: $pass}' ${config-json} > ${runtime-config-path}

    echo "Sourcing ${cfg.depotdownloader-env-file}"
    source ${cfg.depotdownloader-env-file}

    set +a
    set -x

    ${
      (
        if !cfg.use-steam then
          "echo 'Steam support is currently disabled! Resonite will not update!'"
        else
          ''
            ${systemd-notify} --status="Checking manifest..."

            mkdir -p ${working-manifest-directory}
            set +e
            cp -f ${runtime-directory}/manifest_*  ${working-manifest-directory}/
            set -e

            find ${working-manifest-directory} -type f -exec md5sum '{}' + | LC_ALL=C sort | md5sum > ${working-directory}/manifest-pre.txt
            rm -rf ${working-manifest-directory}
            mkdir ${working-manifest-directory}
            ${download-command} ${working-manifest-directory} -manifest-only
            rm -rf ${working-manifest-directory}/.DepotDownloader
            find ${working-manifest-directory} -type f -exec md5sum '{}' + | LC_ALL=C sort | md5sum > ${working-directory}/manifest-post.txt

            if ! ${cmp} -s ${working-directory}/manifest-pre.txt ${working-directory}/manifest-post.txt; then
              echo "Manifest mismatch!"
              ${systemd-notify} --status="Clearing old depot..."

              rm -rf ${runtime-directory} ${mod-builds-cache-directory}
              ${systemd-notify} --status="Downloading new depot..."
              ${download-command} ${runtime-directory}

              ${systemd-notify} --status="Patching binaries..."
              for dir in ${headless-directory}/runtimes/*/; do
                echo "Entering $dir"
                for file in ''${dir}native/*.so; do
                  [ -f "$file" ] || continue  # Skip if it's a literal unexpanded glob
                  echo "Patching $file"
                  ${patchelf-command} $file
                done
              done

              for file in ${headless-directory}/RuntimeData/*; do
                if [ -d "$file" ]; then
                  echo "Skipping directory: $file"
                  continue
                fi
                echo "Patching $file"
                chmod 770 "$file"
                set +e
                ${patchelf-command} $file
                set -e
              done

              ${
                (if cfg.enable-rml then ''${systemd-notify} --status="Installing ResoniteModLoader..."'' else "")
              }

              cp ${working-manifest-directory}/* ${runtime-directory}/
            fi
          ''
      )
    }

    ${
      (
        if cfg.enable-rml then
          ''

            mkdir -p ${headless-directory}/Libraries
            mkdir -p ${headless-directory}/rml_libs
            mkdir -p ${headless-directory}/rml_config
            mkdir -p ${headless-directory}/rml_mods

            chmod -R 770 ${headless-directory}/Libraries
            chmod -R 770 ${headless-directory}/rml_libs
            chmod -R 770 ${headless-directory}/rml_config
            chmod -R 770 ${headless-directory}/rml_mods

            rm -rf ${headless-directory}/Libraries
            rm -rf ${headless-directory}/rml_libs
            rm -rf ${headless-directory}/rml_config
            rm -rf ${headless-directory}/rml_mods

            mkdir -p ${headless-directory}/Libraries
            mkdir -p ${headless-directory}/rml_libs
            mkdir -p ${headless-directory}/rml_config
            mkdir -p ${headless-directory}/rml_mods

            ${build-rml-mods}

            # Loop through and copy each path securely
            ${lib.concatMapStringsSep "\n" (p: ''

              echo "Copying ${toString p} to ${headless-directory}/rml_mods/..."
              cp -f "${toString p}" "${headless-directory}/rml_mods/"
            '') cfg.rml-mods}

            ${lib.concatMapStringsSep "\n" (p: ''

              echo "Copying ${toString p} to ${headless-directory}/rml_config/..."
              cp -f "${toString p}" "${headless-directory}/rml_config/"
            '') cfg.rml-configs}

            chmod -R 770 ${headless-directory}/Libraries
            chmod -R 770 ${headless-directory}/rml_libs
            chmod -R 770 ${headless-directory}/rml_config
            chmod -R 770 ${headless-directory}/rml_mods
          ''
        else
          ""
      )
    }

    # Copy the system's libmsquic to every runtime directory just to be sure
    for runtime_dir in ${headless-directory}/runtimes/*; do
      rid=$(basename "$runtime_dir")
      if [ -d "${headless-directory}/runtimes/$rid/native" ]; then
        rm -f ${headless-directory}/runtimes/$rid/native/libmsquic.so
        ln -s ${pkgs.libmsquic}/lib/libmsquic.so ${headless-directory}/runtimes/$rid/native/libmsquic.so
      fi
    done

    cd ${headless-directory}

    ${
      (
        if !cfg.disable-ready-notify then
          ''${systemd-notify} --ready --status="Executing headless..."''
        else
          ""
      )
    }
    ${(if cfg.disable-ready-notify then ''${systemd-notify} --status="Executing headless..."'' else "")}

    ${
      if cfg.engine-config != null then
        "ENGINE_CONFIG=${cfg.engine-config}"
      else
        (
          if cfg.quic-wan-ip-file != null then
            ''

              WAN_IP=$(tr -d '[:space:]' < "${cfg.quic-wan-ip-file}")
              ENGINE_CONFIG=${working-directory}/EngineConfig.json
              ${lib.getExe pkgs.jq} -n --arg ip "$WAN_IP" '{quicConfig: {publicIP: $ip}}' > $ENGINE_CONFIG
            ''
          else
            ""
        )
    }

    exec ${lib.getExe cfg.dotnet.runtime} ${headless-directory}/Resonite.dll -HeadlessConfig ${runtime-config-path}${
      if cfg.enable-rml then
        " -LoadAssembly ${headless-directory}/Libraries/ResoniteModLoader.dll"
      else
        ""
    }${
      if cfg.engine-config != null || cfg.quic-wan-ip-file != null then
        " -EngineConfig $ENGINE_CONFIG"
      else
        ""
    }${if cfg.use-cloudflare-proxy then " -CloudProfile StagingCloudflare" else ""}
  '';

  config-json = jsonFormat.generate config-filename (
    cfg.config-json
    // {
      dataFolder = resonite-data-directory;
      cacheFolder = resonite-cache-directory;
      logsFolder = log-directory-path;
      loginCredential = null;
      loginPassword = null;
    }
  );
in
{
  options.services.${service-name} = {
    enable = lib.mkEnableOption "Resonite auto-updating headless service";

    username = lib.mkOption {
      type = lib.types.nonEmptyStr;
      default = service-name;
      description = ''
        The name of the user used to execute ${service-name}.
      '';
    };

    groupname = lib.mkOption {
      type = lib.types.nonEmptyStr;
      default = service-name;
      description = ''
        The name of group the user used to execute ${service-name} will belong to.
      '';
    };

    home-directory = lib.mkOption {
      type = lib.types.nonEmptyStr;
      default = "/home/${service-name}";
      description = ''
        The home directory of ${service-name}. Should be persistent.
      '';
    };

    depotdownloader-env-file = lib.mkOption {
      type = lib.types.nonEmptyStr;
      description = ''
        Path to a file containing the DepotDownloader environment (Currently only supports DEPOT_DOWNLOADER_USERNAME, DEPOT_DOWNLOADER_PASSWORD, and DEPOT_DOWNLOADER_BETA_PASSWORD)
      '';
    };

    use-steam = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Use Steam processes. Turning this off is useful in cases where you have the latest binaries but rate limiting is occurring
      '';
    };

    auto-update-interval = lib.mkOption {
      type = lib.types.nonEmptyStr;
      default = "30m";
      description = ''
        The systemd timer interval for automatic updates. See https://www.freedesktop.org/software/systemd/man/latest/systemd.time.html#
      '';
    };

    config-json = lib.mkOption {
      type = lib.types.attrs;
      description = ''
        The Config.json layout for the headless. Data and Cache directories are set to ${resonite-data-directory} and ${resonite-cache-directory} respectively. Log directory is in ${log-directory-path}. MUST NOT contain the headless Resonite account credentials. Use credentials-file to inject them at runtime.
      '';
    };

    credentials-file = lib.mkOption {
      type = lib.types.nonEmptyStr;
      description = ''
        Path to an environment file containing definitions for RESONITE_USERNAME and RESONITE_PASSWORD
      '';
    };

    enable-rml = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Whether to enable ResoniteModLoader.
      '';
    };

    harmony-override = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = if use-vendored-harmony then released-harmony else null;
      description = ''
        Optional path to a 0Harmony.dll to use in place of RML's.
      '';
    };

    disable-ready-notify = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Whether to send the systemd ready notification just prior to starting Resonite. Enabling this flag does NOT change the service type from "notify", if you set it, you should have a mod installed that sends the ready notification from within resonite itself.
      '';
    };

    rml-mods = lib.mkOption {
      type = lib.types.listOf lib.types.path;
      default = [ ];
      description = ''
        A list of ResoniteModLoader mod .dll paths to install.
      '';
    };

    rml-source = lib.mkOption {
      type = lib.types.path;
      default = pkgs.fetchFromGitHub rml-metadata;
      description = "Source path to ResoniteModLoader.";
    };

    engine-config = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      description = "Path used to set the `-EngineConfig` parameter, if present. If set, this overwrites the generated engine config for quic-wan-ip-file";
    };

    quic-wan-ip-file = lib.mkOption {
      type = lib.types.nonEmptyStr;
      default = null;
      description = "Path containing the WAN IP used to configure the QUIC engine config. No effect if engine-config is set.";
    };

    dotnet = lib.mkOption {
      type = lib.types.anything;
      default = pkgs.dotnetCorePackages.dotnet_11;
      example = lib.literalExpression "pkgs.dotnetCorePackages.dotnet_11";
      description = "The dotnet version set to use for building mods and running Resonite.";
    };

    rml-mod-sources = lib.mkOption {
      type = lib.types.nullOr (
        lib.types.listOf (
          lib.types.submodule {
            options = {
              name = lib.mkOption {
                type = lib.types.str;
                description = "Name of the mod library and output .dll.";
                example = "MyMod";
              };
              src = lib.mkOption {
                type = lib.types.path;
                description = "Source code for the mod. Should accept $(ResonitePath) as an environment variable to specify the path to the latest resonite source code";
              };
              environment-statement = lib.mkOption {
                type = lib.types.functionTo lib.types.str;
                default = headless-directory: "ResonitePath=${headless-directory}/";
                example = lib.literalExpression ''headless-directory: "HeadlessPath=''${headless-directory}"'';
                description = "A function taking the full path to the resonite headless binary directory and returning a pre-command environment set string to use for building the mod";
              };

              dotnet = lib.mkOption {
                type = lib.types.anything;
                default = null;
                example = lib.literalExpression "pkgs.dotnetCorePackages.dotnet_11";
                description = "The dotnet version override to use for building this specific mod if not the default.";
              };
            };
          }
        )
      );
      default = null;
      description = ''
        A list of ResoniteModLoader mod sources to install.
      '';
    };

    rml-configs = lib.mkOption {
      type = lib.types.listOf lib.types.path;
      default = [ ];
      description = ''
        A list of ResoniteModLoader mod config .json paths to install.
      '';
    };

    additional-restart-triggers = lib.mkOption {
      type = lib.types.listOf lib.types.anything;
      default = [ ];
      description = ''
        Additional restart triggers for the systemd service
      '';
    };

    use-cloudflare-proxy = lib.mkEnableOption "Use the 'StagingCloudflare' cloud profile.";
  };

  config = lib.mkIf cfg.enable {
    users = {
      groups."${cfg.groupname}" = { };
      users."${cfg.username}" = {
        isSystemUser = true;
        createHome = true;
        group = cfg.groupname;
        home = cfg.home-directory;
      };
    };

    environment.systemPackages = [ force-update ];

    systemd = {
      services = {
        "${service-name}" = {
          description = service-name;
          serviceConfig = {
            User = cfg.username;
            Type = "notify";
            NotifyAccess = "all";
            ExecStart = lib.getExe init-script;
            TimeoutStartSec = "30m";
            Restart = "always";
            RestartSec = "10s";
            RestartMaxDelaySec = "1800s";
            RestartSteps = "100";
            TimeoutStopSec = "15m";
            TimeoutAbortSec = "10m";
            LogsDirectory = service-name;
            RuntimeDirectory = service-name;
            CacheDirectory = cache-directory-name;
            WorkingDirectory = working-directory;
            KillSignal = "SIGINT"; # Resonite doesn't respond to SIGTERM and dies immediately
            WatchdogSignal = "";
          };
          restartTriggers = [
            config-json
            cfg.auto-update-interval
            cfg.rml-source
            cfg.rml-mods
          ]
          ++ cfg.rml-mod-sources
          ++ cfg.additional-restart-triggers;
          wantedBy = [ "multi-user.target" ];
          wants = [ "network-online.target" ];
          after = [ "network-online.target" ];
        };
        "${update-check}" = lib.mkIf cfg.use-steam {
          description = "Update check for ${service-name}";
          serviceConfig = {
            Type = "oneshot";
            ExecStart = lib.getExe update-check-script;
            RuntimeDirectory = update-check;
            CacheDirectory = update-check;
          };
        };
        "${service-name}-restart" = lib.mkIf (cfg.quic-wan-ip-file != null && cfg.engine-config == null) {
          description = "Restart ${service-name}";
          serviceConfig = {
            Type = "oneshot";
            ExecStart = "${pkgs.systemd}/bin/systemctl restart ${service-name}.service";
          };
        };
      };
      timers."${update-check}" = lib.mkIf cfg.use-steam {
        timerConfig = {
          OnActiveSec = cfg.auto-update-interval;
          OnUnitActiveSec = cfg.auto-update-interval;
          Unit = "${update-check}.service";
        };
        wantedBy = [ "timers.target" ];
      };
      paths = {
        "${service-name}-ip-watcher" =
          lib.mkIf (cfg.quic-wan-ip-file != null && cfg.engine-config == null)
            {
              description = "Watch file for changes to ${cfg.quic-wan-ip-file} to restart the ${service-name} service.";
              wantedBy = [ "multi-user.target" ];
              pathConfig = {
                PathChanged = cfg.quic-wan-ip-file;
                Unit = "${service-name}-restart.service";
              };
            };
        "${update-check}" = {
          description = "Watch file for changes to ${force-file-path} to run the ${update-check} service.";
          wantedBy = [ "multi-user.target" ];
          pathConfig.PathChanged = force-file-path;
        };
      };
    };
  };
}
