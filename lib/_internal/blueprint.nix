{
  bpInputs,
  lib,
  helpers,
  systems,
  loaders,
}:
let
  inherit (helpers)
    optionalPathAttrs
    importDir
    withPrefix
    filterPlatforms
    ;
  inherit (systems) mkEachSystem;
  inherit (loaders) resolveExtensions mkLoaders;
in
rec {
  /**
    Internal implementation of `mkBlueprint`.

    Builds the complete set of flake outputs from the project folder structure
    under `src`. Use `mkBlueprint` instead unless you need to override internal
    wiring.

    # Type

    ```
    mkBlueprint' :: {
      inputs :: AttrSet,
      nixpkgs :: AttrSet,
      flake :: AttrSet,
      src :: Path,
      systems :: [ String ],
      extensions :: [ (AttrSet | Path) ],
    } -> AttrSet
    ```

    # Arguments

    inputs
    : The flake inputs.

    nixpkgs
    : nixpkgs configuration (`config` and/or `overlays`).

    flake
    : The current flake (`inputs.self`).

    src
    : The project source path.

    systems
    : List of supported systems.

    extensions
    : Explicitly registered Blueprint extensions.
  */
  mkBlueprint' =
    {
      inputs,
      nixpkgs,
      flake,
      src,
      systems,
      extensions,
    }:
    let
      inherit (resolveExtensions extensions) processors validProcessors;

      specialArgs = {
        inherit inputs flake;
        self = throw "self was renamed to flake";
      };

      inherit
        (mkEachSystem {
          inherit
            inputs
            flake
            nixpkgs
            systems
            unfilteredPackages
            ;
        })
        eachSystem
        systemArgs
        ;

      projectLoaders = mkLoaders {
        inherit
          inputs
          flake
          src
          specialArgs
          nixpkgs
          eachSystem
          systemArgs
          processors
          ;
      };

      inherit (projectLoaders)
        standaloneHomeConfigurations
        hostsByCategory
        modules
        modulesForProcessor
        mkPackagesFor
        blueprintLib
        devShells
        templates
        ;

      # See the comment in mkEachSystem
      unfilteredPackages = lib.traceIf (builtins.pathExists (
        src + "/pkgs"
      )) "blueprint: the /pkgs folder is now /packages" (eachSystem ({ pkgs, ... }: mkPackagesFor pkgs));

      # FIXME: maybe there are two layers to this. The blueprint, and then the mapping to flake outputs.
      blueprintOutputs = {
        formatter = eachSystem (
          { pkgs, perSystem, ... }:
          perSystem.self.formatter or pkgs.nixfmt-tree
        );

        lib = blueprintLib;

        # expose the functor to the top-level
        # FIXME: only if it exists
        __functor = x: inputs.self.lib.__functor x;

        inherit devShells;

        # See the comment in mkEachSystem
        packages = lib.mapAttrs filterPlatforms unfilteredPackages;

        inherit mkPackagesFor;

        # Defining homeConfigurations under legacyPackages allows the home-manager CLI
        # to automatically detect the right output for the current system without
        # either manually defining the pkgs set (requires explicit system) or breaking
        # nix3 CLI output (`packages` output expects flat attrset)
        # FIXME: Find another way to make this work without introducing legacyPackages.
        #        May involve changing upstream home-manager.
        legacyPackages = standaloneHomeConfigurations;

        darwinConfigurations = lib.mapAttrs (_: x: x.value) (hostsByCategory.darwinConfigurations or { });
        nixosConfigurations = lib.mapAttrs (_: x: x.value) (hostsByCategory.nixosConfigurations or { });
        systemConfigs = lib.mapAttrs (_: x: x.value) (hostsByCategory.systemConfigs or { });
        robotnixConfigurations = lib.mapAttrs (_: x: x.value) (
          hostsByCategory.robotnixConfigurations or { }
        );
        nixOnDroidConfigurations = lib.mapAttrs (_: x: x.value) (
          hostsByCategory.nixOnDroidConfigurations or { }
        );

        inherit modules;

        darwinModules = modules.darwin or { };
        homeModules = modules.home or { };
        # TODO: how to extract NixOS tests?
        nixosModules = modules.nixos or { };

        inherit templates;

        checks = eachSystem (
          { system, pkgs, ... }:
          lib.mergeAttrsList (
            [
              # add all the supported packages, and their passthru.tests to checks
              (withPrefix "pkgs-" (
                lib.concatMapAttrs (
                  pname: package:
                  {
                    ${pname} = package;
                  }
                  # also add the passthru.tests to the checks
                  // (lib.mapAttrs' (tname: test: {
                    name = "${pname}-${tname}";
                    value = test;
                  }) (filterPlatforms system (package.passthru.tests or { })))
                ) (filterPlatforms system (inputs.self.packages.${system} or { }))
              ))
              # build all the devshells
              (withPrefix "devshell-" (inputs.self.devShells.${system} or { }))
              # add nixos system closures to checks
              (withPrefix "nixos-" (
                lib.mapAttrs (_: x: x.config.system.build.toplevel) (
                  lib.filterAttrs (_: x: x.pkgs.stdenv.hostPlatform.system == system) (
                    inputs.self.nixosConfigurations or { }
                  )
                )
              ))
              # add darwin system closures to checks
              (withPrefix "darwin-" (
                lib.mapAttrs (_: x: x.config.system.build.toplevel) (
                  lib.filterAttrs (_: x: x.pkgs.stdenv.hostPlatform.system == system) (
                    inputs.self.darwinConfigurations or { }
                  )
                )
              ))
              # add home-manager standalone closures to checks
              (withPrefix "home-" (
                lib.mapAttrs (_: x: x.activationPackage) (
                  inputs.self.legacyPackages.${system}.homeConfigurations or { }
                )
              ))
              # add system-manager closures to checks
              (withPrefix "system-" (
                lib.mapAttrs (_: x: x) (
                  lib.filterAttrs (_: x: x.system == system) (inputs.self.systemConfigs or { })
                )
              ))
              # add home-manager closures to checks
              (withPrefix "user-" (
                lib.mapAttrs (_: x: x.activationPackage) (
                  (inputs.self.legacyPackages.${system}.homeConfigurations or { })
                )
              ))
              # load checks from the /checks folder. Those take precedence over the others.
              (filterPlatforms system (
                optionalPathAttrs (src + "/checks") (
                  path:
                  let
                    importChecksFn = lib.mapAttrs (
                      pname: { path, ... }: import path (systemArgs.${system} // { inherit pname; })
                    );
                  in
                  importDir path importChecksFn
                )
              ))
            ]
            ++ (lib.optional (inputs.self.lib.tests or { } != { }) {
              lib-tests = pkgs.runCommandLocal "lib-tests" { nativeBuildInputs = [ pkgs.nix-unit ]; } ''
                export HOME="$(realpath .)"
                export NIX_CONFIG='
                extra-experimental-features = nix-command flakes
                flake-registry = ""
                '

                nix-unit --flake path:${flake}#lib.tests ${
                  toString (
                    lib.mapAttrsToList (k: v: "--override-input ${k} ${v}") (builtins.removeAttrs inputs [ "self" ])
                  )
                }

                touch $out
              '';
            })
          )
        );
      };
    in
    assert lib.assertMsg validProcessors
      "Blueprint processors require unique .nix file names, callable evaluators and names/files distinct from built-in OS types";
    lib.foldl' (
      outputs: name:
      let
        type = processors.${name};
        evaluated = type.evaluate {
          inherit
            inputs
            flake
            lib
            eachSystem
            ;
          modules = modulesForProcessor name type;
        };
        conflicts = builtins.attrNames (builtins.intersectAttrs outputs evaluated);
      in
      if conflicts != [ ] then
        throw "Blueprint processor '${name}' conflicts with existing outputs: ${lib.concatStringsSep ", " conflicts}"
      else
        outputs // evaluated
    ) blueprintOutputs (builtins.attrNames processors);

  /**
    Create a new Blueprint flake.

    This is the main entry point for consumers. It takes the project inputs,
    an optional `prefix` under which the Blueprint folder structure lives,
    nixpkgs configuration and a list of systems, and returns the generated
    flake outputs.

    # Type

    ```
    mkBlueprint :: {
      inputs :: AttrSet,
      prefix :: Path | String | null,
      extensions :: [ (AttrSet | Path) ],
      nixpkgs :: { config :: AttrSet; overlays :: [ Overlay ]; },
      systems :: [ String ] | Path,
    } -> AttrSet
    ```

    # Arguments

    inputs
    : The flake inputs. `inputs.self` is the flake being built.

    prefix
    : Optional sub-directory under `inputs.self` where the Blueprint
      structure lives. Can be `null`, a `Path`, or a `String`.

    extensions
    : Explicitly registered Blueprint extensions (attribute sets or importable paths).

    nixpkgs
    : nixpkgs configuration (`config` and/or `overlays`).

    systems
    : List of supported systems, or a path to a nix-systems file.
  */
  mkBlueprint =
    {
      # Pass the flake inputs to blueprint
      inputs,
      # Load the blueprint from this path
      prefix ? null,
      # Additional extensions can be values exported by other flakes or paths.
      extensions ? [ ],
      # Used to configure nixpkgs
      nixpkgs ? {
        config = { };
      },
      # The systems to generate the flake for
      systems ? inputs.systems or bpInputs.systems,
    }:
    mkBlueprint' {
      inputs = bpInputs // inputs;
      flake = inputs.self;

      inherit nixpkgs extensions;

      src =
        if prefix == null then
          inputs.self
        else if builtins.isPath prefix then
          prefix
        else if builtins.isString prefix then
          "${inputs.self}/${prefix}"
        else
          throw "${builtins.typeOf prefix} is not supported for the prefix";

      # Make compatible with github:nix-systems/default
      systems = if lib.isList systems then systems else import systems;
    };
}
