{
  hosts.local = {
    fileName = "local.nix";
    evaluate = { modules, ... }: { localHosts = builtins.attrNames modules; };
  };
}
