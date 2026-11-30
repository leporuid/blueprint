{
  # Tests override these inputs with the local Blueprint and provider fixtures.
  inputs.blueprint.url = "github:NonLogicalDev/lib.numtide-blueprint";
  inputs.provider.url = "github:example/blueprint-extension";
  outputs =
    inputs:
    inputs.blueprint {
      inherit inputs;
      extensions = [ inputs.provider.blueprintExtensions.example ];
      systems = [ "x86_64-linux" ];
    };
}
