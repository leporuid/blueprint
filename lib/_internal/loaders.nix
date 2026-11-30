{
  lib,
  helpers,
  systems,
}:
let
  inherit (helpers)
    optionalPathAttrs
    tryImport
    importTomlFilesAt
    importDir
    entriesPath
    ;
  inherit (systems) mkPerSystem;
in
{
  /**
    Validate and compose explicitly registered Blueprint extensions.

    # Type

    ```
    resolveExtensions :: [ (AttrSet | Path) ] -> {
      processors :: AttrSet,
      validProcessors :: Bool,
    }
    ```
  */
  resolveExtensions =
    extensions:
    let
      # Extension files declare the Blueprint area they contribute to. Only
      # host processors have a contract today; reject unknown areas explicitly.
      declaredExtensions = lib.imap0 (index: value: {
        name = "extensions[${toString index}]";
        inherit value;
      }) extensions;

      processors = lib.foldl' (
        registered: declaration:
        let
          extension =
            if builtins.isPath declaration.value then import declaration.value else declaration.value;
          unknown = builtins.filter (scope: scope != "hosts") (builtins.attrNames extension);
          hostProcessors = extension.hosts or { };
          conflicts = builtins.attrNames (builtins.intersectAttrs registered hostProcessors);
        in
        assert lib.assertMsg (builtins.isAttrs extension)
          "Blueprint extension '${declaration.name}' must return an attribute set";
        assert lib.assertMsg (unknown == [ ])
          "Blueprint extension '${declaration.name}' has unsupported scopes: ${lib.concatStringsSep ", " unknown}";
        assert lib.assertMsg (builtins.isAttrs hostProcessors)
          "Blueprint extension '${declaration.name}'.hosts must be a processor attribute set";
        if conflicts != [ ] then
          throw "Blueprint extension '${declaration.name}' registers duplicate host processors: ${lib.concatStringsSep ", " conflicts}"
        else
          registered // hostProcessors
      ) { } declaredExtensions;

      reservedClasses = [
        "nixos"
        "nix-darwin"
        "system-manager"
        "robotnix"
        "nix-on-droid"
      ];
      reservedFiles = [
        "default.nix"
        "configuration.nix"
        "rpi-configuration.nix"
        "darwin-configuration.nix"
        "system-configuration.nix"
      ];
      typeFiles = lib.mapAttrsToList (_: type: type.fileName) processors;
      validProcessors =
        builtins.all (
          name:
          let
            type = processors.${name};
          in
          !(builtins.elem name reservedClasses)
          && builtins.isString type.fileName
          && builtins.match "[^/]+\\.nix" type.fileName != null
          && !(builtins.elem type.fileName reservedFiles)
          && builtins.isFunction type.evaluate
        ) (builtins.attrNames processors)
        && builtins.length (lib.unique typeFiles) == builtins.length typeFiles;
    in
    {
      inherit processors validProcessors;
    };

  /**
    Create directory and flake-output loaders for a Blueprint project.
  */
  mkLoaders =
    {
      inputs,
      flake,
      src,
      specialArgs,
      nixpkgs,
      eachSystem,
      systemArgs,
      processors,
    }:
    rec {
      # Adds the perSystem argument to the NixOS and Darwin modules
      perSystemArgsModule = system: {
        _module.args.perSystem = systemArgs.${system}.perSystem;
      };

      perSystemModule =
        { config, ... }:
        {
          imports = [ (perSystemArgsModule config.nixpkgs.hostPlatform.system) ];
        };

      perSystemHMModule =
        { osConfig, ... }:
        {
          imports = [ (perSystemArgsModule osConfig.nixpkgs.hostPlatform.system) ];
        };

      perSystemSMModule =
        { config, ... }:
        {
          imports = [ (perSystemArgsModule config.nixpkgs.hostPlatform) ];
        };

      # Share the per-system pkgs blueprint already instantiated (with the
      # configured nixpkgs.config/overlays applied) instead of having the
      # NixOS/nix-darwin module system import nixpkgs a second time with
      # the same settings.
      #
      # Only injected when blueprint actually has config/overlays to
      # propagate; otherwise hosts keep full control of their nixpkgs.*
      # options. mkDefault so a host can still set its own nixpkgs.pkgs.
      nixpkgsConfigModule =
        if (nixpkgs.config or { }) == { } && (nixpkgs.overlays or [ ]) == [ ] then
          { }
        else
          (
            { config, lib, ... }:
            {
              nixpkgs.pkgs = lib.mkDefault systemArgs.${config.nixpkgs.hostPlatform.system}.pkgs;
            }
          );

      home-manager =
        inputs.home-manager
          or (throw ''home configurations require Home Manager. To fix this, add `inputs.home-manager.url = "github:nix-community/home-manager";` to your flake'');

      devshellFromTOML =
        perSystem: path:
        let
          devshell =
            perSystem.devshell
              or (throw ''Loading TOML devshells requires `inputs.devshell.url = "github:numtide/devshell";` in your flake'');
        in
        devshell.mkShell {
          _module.args = {
            inherit perSystem;
          }; # so that devshell modules can access self exported packages.
          imports = [ (devshell.importTOML path) ];
        };

      # Sets up declared users without any user intervention, and sets the
      # options that most people would set anyway. The module is only returned
      # if home-manager is an input and the host has at least one user with a
      # home manager configuration. With this module, most users will not need
      # to manually configure Home Manager at all.
      mkHomeUsersModule =
        hostname: homeManagerModule:
        let
          module =
            { ... }:
            {
              imports = [ homeManagerModule ];
              home-manager.sharedModules = [ perSystemHMModule ];
              home-manager.extraSpecialArgs = specialArgs;
              home-manager.users = homesNested.${hostname};
              home-manager.useGlobalPkgs = lib.mkDefault true;
              home-manager.useUserPackages = lib.mkDefault true;
            };
        in
        lib.optional (builtins.hasAttr hostname homesNested) module;

      # Generic users not tied to a host: users/<username>/home-configuration.nix or users/<username>.nix
      homesGeneric =
        let
          getEntryPath =
            _username: userEntry:
            if userEntry.type == "regular" && lib.hasSuffix ".nix" userEntry.path then
              userEntry.path
            else if builtins.pathExists (userEntry.path + "/home-configuration.nix") then
              userEntry.path + "/home-configuration.nix"
            else
              null;

          mkUsers =
            userEntries:
            let
              users = lib.mapAttrs getEntryPath userEntries;
            in
            lib.filterAttrs (_name: value: value != null) users;
        in
        importDir (src + "/users") mkUsers;

      # Attribute set mapping hostname (defined in hosts/) to a set of home
      # configurations (modules) for that host. If a host has no home
      # configuration, it will be omitted from the set. Likewise, if the user
      # directory does not contain a home-configuration.nix file, it will
      # be silently omitted - not defining a configuration is not an error.
      homesNested =
        let
          getEntryPath =
            _username: userEntry:
            if userEntry.type == "regular" then
              userEntry.path
            else if builtins.pathExists (userEntry.path + "/home-configuration.nix") then
              userEntry.path + "/home-configuration.nix"
            else
              null;

          # Returns an attrset mapping username to home configuration path. It may be empty
          # if no users have a home configuration.
          mkHostUsers =
            userEntries:
            let
              hostUsers = lib.mapAttrs getEntryPath userEntries;
            in
            lib.filterAttrs (_name: value: value != null) hostUsers;

          mkHosts =
            hostEntries:
            let
              hostDirs = lib.filterAttrs (_: entry: entry.type == "directory") hostEntries;
              hostToUsers = _hostname: entry: importDir (entry.path + "/users") mkHostUsers;
              hosts = lib.mapAttrs hostToUsers hostDirs;
            in
            lib.filterAttrs (_hostname: users: users != { }) hosts;
        in
        importDir (src + "/hosts") mkHosts;

      # Attrset of ${system}.homeConfigurations."${username}@${hostname}"
      standaloneHomeConfigurations =
        let
          mkHomeConfiguration =
            {
              username,
              modulePath,
              pkgs,
              system,
            }:
            home-manager.lib.homeManagerConfiguration {
              inherit pkgs;
              extraSpecialArgs = specialArgs;
              modules = [
                (perSystemArgsModule system)
                modulePath
                (
                  { config, ... }:
                  {
                    home.username = lib.mkDefault username;
                    # Home Manager would use builtins.getEnv prior to 20.09, but
                    # this feature was removed to make it pure. However, since
                    # we know the operating system and username ahead of time,
                    # it's safe enough to automatically set a default for the home
                    # directory and let users customize it if they want. This is
                    # done automatically in the NixOS or nix-darwin modules too.
                    home.homeDirectory =
                      let
                        username = config.home.username;
                        homeDir = if pkgs.stdenv.hostPlatform.isDarwin then "/Users/${username}" else "/home/${username}";
                      in
                      lib.mkDefault homeDir;
                  }
                )
              ];
            };

          homesFlat = lib.concatMapAttrs (
            hostname: hostUserModules:
            lib.mapAttrs' (username: modulePath: {
              name = "${username}@${hostname}";
              value = {
                inherit hostname username modulePath;
              };
            }) hostUserModules
          ) homesNested;
        in
        eachSystem (
          { pkgs, system, ... }:
          {
            homeConfigurations =
              lib.mapAttrs (
                _name: homeData:
                mkHomeConfiguration {
                  inherit (homeData) modulePath username;
                  inherit pkgs system;
                }
              ) homesFlat
              // lib.mapAttrs (
                username: modulePath:
                mkHomeConfiguration {
                  inherit
                    pkgs
                    system
                    username
                    modulePath
                    ;
                }
              ) homesGeneric;
          }
        );

      hosts = importDir (src + "/hosts") (
        entries:
        let
          loadDefaultFn = { class, value }@inputs: inputs;

          loadDefault = hostName: path: loadDefaultFn (import path { inherit flake inputs hostName; });

          loadNixOS = hostName: path: {
            class = "nixos";
            value = inputs.nixpkgs.lib.nixosSystem {
              modules = [
                nixpkgsConfigModule
                perSystemModule
                path
              ]
              ++ mkHomeUsersModule hostName home-manager.nixosModules.default;
              specialArgs = specialArgs // {
                inherit hostName;
                isNixOS = true;
                isDarwin = false;
                class = "nixos";
              };
            };
          };

          loadNixOSRPi =
            hostName: path:
            let
              nixos-raspberrypi =
                inputs.nixos-raspberrypi
                  or (throw ''${path} depends on nixos-raspberrypi. To fix this, add `inputs.nixos-raspberrypi.url = "github:nvmd/nixos-raspberrypi";` to your flake'');
            in
            {
              class = "nixos";
              value = nixos-raspberrypi.lib.nixosSystem {
                modules = [
                  nixpkgsConfigModule
                  perSystemModule
                  path
                ]
                ++ mkHomeUsersModule hostName home-manager.nixosModules.default;
                specialArgs = specialArgs // {
                  inherit hostName;
                  nixos-raspberrypi = inputs.nixos-raspberrypi;
                  isNixOS = true;
                  isDarwin = false;
                  class = "nixos";
                };
              };
            };

          loadNixDarwin =
            hostName: path:
            let
              nix-darwin =
                inputs.nix-darwin
                  or (throw ''${path} depends on nix-darwin. To fix this, add `inputs.nix-darwin.url = "github:Lnl7/nix-darwin";` to your flake'');
            in
            {
              class = "nix-darwin";
              value = nix-darwin.lib.darwinSystem {
                modules = [
                  nixpkgsConfigModule
                  perSystemModule
                  path
                ]
                ++ mkHomeUsersModule hostName home-manager.darwinModules.default;
                specialArgs = specialArgs // {
                  inherit hostName;
                  isDarwin = true;
                  isNixOS = false;
                  class = "nix-darwin";
                };
              };
            };

          loadSystemManager =
            hostName: path:
            let
              system-manager =
                inputs.system-manager
                  or (throw ''${path} depends on system-manager. To fix this, add `inputs.system-manager.url = "github:numtide/system-manager"; to your flake'');
            in
            {
              class = "system-manager";
              value = system-manager.lib.makeSystemConfig {
                modules = [
                  nixpkgsConfigModule
                  perSystemSMModule
                  path
                ]
                ++ mkHomeUsersModule hostName home-manager.nixosModules.default;
                extraSpecialArgs = specialArgs // {
                  inherit hostName;
                  isDarwin = false;
                  isNixOS = false;
                  class = "system-manager";
                };
              };
            };

          loadHost =
            name:
            { path, ... }:
            if builtins.pathExists (path + "/default.nix") then
              loadDefault name (path + "/default.nix")
            else if builtins.pathExists (path + "/configuration.nix") then
              loadNixOS name (path + "/configuration.nix")
            else if builtins.pathExists (path + "/rpi-configuration.nix") then
              loadNixOSRPi name (path + "/rpi-configuration.nix")
            else if builtins.pathExists (path + "/darwin-configuration.nix") then
              loadNixDarwin name (path + "/darwin-configuration.nix")
            else if builtins.pathExists (path + "/system-configuration.nix") then
              loadSystemManager name (path + "/system-configuration.nix")
            else if
              builtins.any (type: builtins.pathExists (path + "/${type.fileName}")) (
                builtins.attrValues processors
              )
            then
              # Registered capabilities are collected independently below,
              # including alongside any operating-system configuration.
              null
            else if builtins.hasAttr name homesNested then
              # If there are any home configurations defined for this host, they
              # must be standalone configurations since there is no OS config.
              # No config should be returned, but no error should be thrown either.
              null
            else
              throw "host '${name}' does not have a configuration";

          hostsOrNull = lib.mapAttrs loadHost entries;
        in
        lib.filterAttrs (_n: v: v != null) hostsOrNull
      );

      modulesForProcessor =
        name: type:
        let
          fromFiles = importDir (src + "/hosts") (
            entries:
            lib.mapAttrs (_: { path, ... }: path + "/${type.fileName}") (
              lib.filterAttrs (_: { path, ... }: builtins.pathExists (path + "/${type.fileName}")) entries
            )
          );
          # An explicit class/value selects this type's module. It overrides
          # its conventional sibling file, without hiding other capabilities.
          fromDefaults = lib.mapAttrs (_: host: host.value) (
            lib.filterAttrs (_: host: host.class == name) hosts
          );
        in
        fromFiles // fromDefaults;

      hostsByCategory = lib.mapAttrs (_: hosts: lib.listToAttrs hosts) (
        lib.groupBy (
          x:
          if x.value.class == "nixos" then
            "nixosConfigurations"
          else if x.value.class == "nix-darwin" then
            "darwinConfigurations"
          else if x.value.class == "system-manager" then
            "systemConfigs"
          else if x.value.class == "robotnix" then
            "robotnixConfigurations"
          else if x.value.class == "nix-on-droid" then
            "nixOnDroidConfigurations"
          else
            throw "host '${x.name}' of class '${x.value.class or "unknown"}' not supported"
        ) (lib.attrsToList (lib.filterAttrs (_: host: !(builtins.hasAttr host.class processors)) hosts))
      );

      publisherArgs = {
        inherit flake inputs;
      };

      expectsPublisherArgs =
        module:
        builtins.isFunction module
        && builtins.all (arg: builtins.elem arg (builtins.attrNames publisherArgs)) (
          builtins.attrNames (builtins.functionArgs module)
        );

      # Checks if the given module is wrapped in a function accepting one or more of publisherArgs.
      # If so, call that function. This allows modules to refer to the flake where it is
      # defined, while the module arguments "flake", "inputs" and "perSystem" refer to the flake
      # where the module is consumed.
      injectPublisherArgs =
        modulePath:
        let
          module = import modulePath;
        in
        if expectsPublisherArgs module then
          lib.setDefaultModuleLocation modulePath (module publisherArgs)
        else
          lib.setDefaultModuleLocation modulePath module;

      modules =
        let
          path = src + "/modules";
          moduleDirs = builtins.attrNames (
            lib.filterAttrs (_name: value: value == "directory") (builtins.readDir path)
          );
        in
        lib.optionalAttrs (builtins.pathExists path) (
          lib.genAttrs moduleDirs (
            name:
            lib.mapAttrs (_name: moduleDir: injectPublisherArgs moduleDir) (
              importDir (path + "/${name}") entriesPath
            )
          )
        );

      packageEntries =
        (optionalPathAttrs (src + "/packages") (path: importDir path lib.id))
        // (optionalPathAttrs (src + "/package.nix") (path: {
          default = {
            inherit path;
          };
        }))
        // (optionalPathAttrs (src + "/formatter.nix") (path: {
          formatter = {
            inherit path;
          };
        }));

      /**
        Load the `packages/` tree against a given nixpkgs instance.

        Packages get the same scope arguments as via `systemArgs` (`pkgs`,
        `flake`, `inputs`, `system`, `perSystem`, `pname`). `perSystem.self`
        resolves within this scope so intra-set references stay consistent
        with the supplied nixpkgs.

        Used internally for `packages.<system>` (with Blueprint's own `pkgs`)
        and exposed so consumers can build an overlay that uses their `pkgs`
        instead.

        # Type

        ```
        mkPackagesFor :: AttrSet -> AttrSet
        ```

        # Arguments

        pkgs
        : The nixpkgs instance to build the packages against.
      */
      mkPackagesFor =
        pkgs:
        let
          system = pkgs.stdenv.hostPlatform.system;
          scope = lib.makeScope lib.callPackageWith (self: {
            inherit
              inputs
              flake
              pkgs
              system
              ;
            perSystem = mkPerSystem {
              inherit inputs system;
              selfPackages = self.packageSet;
            };
            # NB: lib.makeScope reserves `packages` for its generator
            # function, so the result lives under a different name.
            packageSet = lib.mapAttrs (
              pname: { path, ... }: self.newScope { inherit pname; } path { }
            ) packageEntries;
          });
        in
        scope.packageSet;

      blueprintLib =
        let
          # Load all lib/{*,*/default}.nix files, excluding internal (_-prefixed) entries
          fullLib = importDir (src + "/lib") (
            entries:
            lib.mapAttrs (_name: { path, ... }: tryImport path specialArgs) (
              lib.filterAttrs (name: _: !(lib.hasPrefix "_" name)) entries
            )
          );
        in
        # Merge: lib/default.nix takes precedence, then add auto-imported files
        lib.removeAttrs fullLib [ "default" ] // fullLib.default or { };

      devShells =
        let
          namedNix = (
            optionalPathAttrs (src + "/devshells") (
              path:
              (importDir path (
                entries:
                eachSystem (
                  { newScope, ... }:
                  lib.mapAttrs (pname: { path, ... }: newScope { inherit pname; } path { }) (
                    lib.filterAttrs (
                      _name:
                      { path, type }:
                      type == "regular" || (type == "directory" && lib.pathExists "${path}/default.nix")
                    ) entries
                  )
                )
              ))
            )
          );

          namedToml = (
            optionalPathAttrs (src + "/devshells") (
              path:
              (importTomlFilesAt path (
                entries:
                eachSystem (
                  { newScope, perSystem, ... }:
                  lib.mapAttrs (
                    pname: { path, ... }: newScope { inherit pname; } (_: devshellFromTOML perSystem path) { }
                  ) entries
                )
              ))
            )
          );

          defaultNix = (
            optionalPathAttrs (src + "/devshell.nix") (
              path:
              eachSystem (
                { newScope, ... }:
                {
                  default = newScope { pname = "default"; } path { };
                }
              )
            )
          );

          defaultToml = (
            optionalPathAttrs (src + "/devshell.toml") (
              path:
              eachSystem (
                { newScope, perSystem, ... }:
                {
                  default = newScope { pname = "default"; } (_: devshellFromTOML perSystem path) { };
                }
              )
            )
          );

          merge =
            prev: item:
            let
              systems = lib.attrNames (prev // item);
              mergeSystem = system: { ${system} = (prev.${system} or { }) // (item.${system} or { }); };
              mergedSystems = builtins.map mergeSystem systems;
            in
            lib.mergeAttrsList mergedSystems;
        in
        lib.foldl merge { } [
          namedToml
          namedNix
          defaultToml
          defaultNix
        ];

      templates = importDir (src + "/templates") (
        entries:
        lib.mapAttrs (
          name:
          { path, ... }:
          {
            path = path;
            description =
              if builtins.pathExists (path + "/flake.nix") then
                (import (path + "/flake.nix")).description or name
              else
                name;
          }
        ) entries
      );
    };
}
