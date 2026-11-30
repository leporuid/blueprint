{
  description = "Example flake exporting a Blueprint extension";
  outputs = _: {
    blueprintExtensions.example.hosts.external = {
      fileName = "external.nix";
      evaluate = { modules, ... }: { externalHosts = builtins.attrNames modules; };
    };
  };
}
