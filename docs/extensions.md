# Extensions

Blueprint enables extensions only through its `extensions` argument, which defaults to an empty list. Each entry is an extension attribute set or a Nix path to a file or directory that imports to one. Entries can come from another flake's outputs, local imports, or inline values. The supported extension area is `hosts`; unknown areas fail explicitly. Files in an `extensions/` directory have no effect unless listed.

For example, a provider flake can export an extension and a consumer can enable it alongside a local extension:
```nix
# Provider flake outputs
outputs = inputs: {
  blueprintExtensions.example = import ./extensions/example.nix;
};

# Consumer flake outputs (after declaring inputs.provider)
outputs = inputs: inputs.blueprint {
  inherit inputs;
  prefix = ./.;
  extensions = [
    inputs.provider.blueprintExtensions.example
    ./other-extension.nix
  ];
};
```

Pass an extension value, not a flake itself. Every listed extension is validated; duplicate processor names or files are errors regardless of origin.

```nix
# extensions/example.nix
{
  hosts.example = {
    fileName = "example-configuration.nix";
    evaluate = { modules, eachSystem, lib, ... }: {
      exampleConfigurations = eachSystem ({ pkgs, perSystem, system, ... }:
        lib.mapAttrs (hostName: module: lib.evalModules {
          specialArgs = { inherit pkgs perSystem system hostName; };
          modules = [ ./example-options.nix module ];
        }) modules
      );
    };
  };
}
```

One extension can register multiple host processors. Blueprint calls each processor once with `modules` (host name to module), `eachSystem`, `inputs`, `flake` and `lib`. The callback returns a flake-output attribute set; it decides output names and whether to use `eachSystem`. That function supplies Blueprint's existing controller `pkgs`, `perSystem`, `system`, `inputs` and `flake` context. Use that context rather than rebuilding package sets from filtered outputs: Blueprint's unfiltered project-package scope avoids evaluation cycles.

All registered files are discovered independently, including beside an OS configuration or another capability. A host's `default.nix` may return `{ class = "example"; value = ./other-module.nix; }`; that value takes precedence over the conventional file for its matching processor only. Unknown classes remain errors.

Processor names must be unique across extensions. Built-in OS class names and configuration file names are reserved. Registered file names must be distinct `.nix` basenames. Evaluators cannot overwrite Blueprint outputs or another evaluator's output; conflicting names fail explicitly. Blueprint contains no backend-specific schemas, target resolution, secret handling or deployment execution.

The optional `prefix` selects the Blueprint source directory, as described in the configuration guide.
