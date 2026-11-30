{ lib }:
rec {
  /**
    Resolve `perSystem.<input>` for every flake input.

    For `inputs.self`, `selfPackages` is merged instead of
    `self.packages.${system}` so the caller can break the
    `packages → filterPlatforms → perSystem.self → packages` cycle
    (see the comment on `unfilteredPackages` in `mkEachSystem`) and,
    in the overlay case, point intra-set references at the set built
    against the caller's nixpkgs.

    # Type

    ```
    mkPerSystem :: {
      inputs :: AttrSet,
      system :: String,
      selfPackages :: AttrSet,
    } -> AttrSet
    ```

    # Arguments

    inputs
    : The flake inputs.

    system
    : The system to resolve for.

    selfPackages
    : The package set used for `inputs.self`.
  */
  mkPerSystem =
    {
      inputs,
      system,
      selfPackages,
    }:
    lib.mapAttrs (
      name: input:
      (input.legacyPackages.${system} or { })
      // (if name == "self" then selfPackages else input.packages.${system} or { })
    ) inputs;

  /**
    Generate the top-level per-system attributes for a flake.

    Designed to work with https://github.com/nix-systems.

    This function memoises per-system arguments in `systemArgs` and exposes an
    `eachSystem` helper that maps a callback over all supported systems.

    # Type

    ```
    mkEachSystem :: {
      inputs :: AttrSet,
      flake :: AttrSet,
      systems :: [ String ],
      nixpkgs :: { config :: AttrSet; overlays :: [ Overlay ]; },
      unfilteredPackages :: AttrSet,
    } -> { systemArgs :: AttrSet; eachSystem :: (AttrSet -> AttrSet) -> AttrSet; }
    ```

    # Arguments

    inputs
    : The flake inputs.

    flake
    : The current flake (`inputs.self`).

    systems
    : List of supported systems.

    nixpkgs
    : nixpkgs configuration (`config` and/or `overlays`).

    unfilteredPackages
    : Per-system package set, used to break the `perSystem` ↔ `packages`
      infinite recursion.
  */
  mkEachSystem =
    {
      inputs,
      flake,
      systems,
      nixpkgs,
      # We need to treat the packages that are being defined in self differently,
      # since otherwise we trigger infinite recursion when perSystem is defined in
      # terms of the packages defined by self, and self uses perSystem to define
      # its packages.
      # We run into the infrec when trying to filter out packages based on their
      # meta attributes, since that actually requires evaluating the package's derivation
      # and can then in turn change the value of perSystem (by removing packages),
      # which then requires to evaluate the package again, and so on and so forth.
      # To break this cycle, we define perSystem in terms of the filesystem hierarchy,
      # and not based on self.packages, and we don't apply any filtering based on
      # meta attributes yet.
      # The actual self.packages, can then be the filtered set of packages.
      unfilteredPackages,
    }:
    let
      # Memoize the args per system
      systemArgs = lib.genAttrs systems (
        system:
        let
          perSystem = mkPerSystem {
            inherit inputs system;
            selfPackages = unfilteredPackages.${system};
          };

          # Handle nixpkgs specially.
          pkgs =
            if (nixpkgs.config or { }) == { } && (nixpkgs.overlays or [ ]) == [ ] then
              perSystem.nixpkgs
            else
              import inputs.nixpkgs {
                inherit system;
                config = nixpkgs.config or { };
                overlays = nixpkgs.overlays or [ ];
              };
        in
        lib.makeScope lib.callPackageWith (_: {
          inherit
            inputs
            perSystem
            flake
            pkgs
            system
            ;
        })
      );

      eachSystem = f: lib.genAttrs systems (system: f systemArgs.${system});
    in
    {
      inherit systemArgs eachSystem;
    };
}
