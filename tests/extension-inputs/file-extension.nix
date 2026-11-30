{
  hosts.file = {
    fileName = "file.nix";
    evaluate = { modules, ... }: { fileHosts = builtins.attrNames modules; };
  };
}
