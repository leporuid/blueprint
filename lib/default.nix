{ inputs, ... }:
# Public entry point for the Blueprint library
let
  bpInputs = inputs;
  inherit (bpInputs.nixpkgs) lib;
  helpers = import ./_internal/helpers.nix { inherit lib; };
  systems = import ./_internal/systems.nix { inherit lib; };
  loaders = import ./_internal/loaders.nix {
    inherit
      lib
      helpers
      systems
      ;
  };
  blueprint = import ./_internal/blueprint.nix {
    inherit
      bpInputs
      lib
      helpers
      systems
      loaders
      ;
  };
in
rec {
  inherit (blueprint) mkBlueprint;

  tests = {
    testPass = {
      expr = 1;
      expected = 1;
    };
    testExtensionInputs = {
      expr = import ../tests/extension-inputs { inputs = bpInputs; };
      expected = true;
    };
  };

  /**
    Make `lib.blueprint` callable as a function.

    Calling `inputs.blueprint { inherit inputs; }` is equivalent to
    `inputs.blueprint.lib.mkBlueprint { inherit inputs; }`.
  */
  __functor = _: mkBlueprint;
}
