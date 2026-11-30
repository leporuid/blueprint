{
  inputs,
  provider ? (import ./provider/flake.nix).outputs { },
}:
let
  allInputs = inputs // {
    inherit provider;
  };
  blueprint = import ../../lib { inputs = allInputs; };
  supplied = {
    hosts.supplied = {
      fileName = "supplied.nix";
      evaluate = { modules, ... }: { suppliedHosts = builtins.attrNames modules; };
    };
  };
  start =
    extensions:
    blueprint {
      inputs = allInputs;
      prefix = ./project;
      systems = [ "x86_64-linux" ];
      inherit extensions;
    };
  outputs = start [
    ./project/extensions/local.nix
    supplied
    ./file-extension.nix
    allInputs.provider.blueprintExtensions.example
  ];
  defaultOutputs = blueprint {
    inputs = allInputs;
    prefix = ./project;
    systems = [ "x86_64-linux" ];
  };
  unlistedOutputs = start [ supplied ];
  fails = value: !(builtins.tryEval (builtins.deepSeq value true)).success;
in
assert outputs.localHosts == [ "demo" ];
assert outputs.suppliedHosts == [ "demo" ];
assert outputs.fileHosts == [ "demo" ];
assert outputs.externalHosts == [ "demo" ];
assert !(defaultOutputs ? localHosts);
assert !(unlistedOutputs ? localHosts);
assert fails (
  builtins.attrNames (start [
    supplied
    supplied
  ])
);
assert fails (
  builtins.attrNames (start [
    ./project/extensions/local.nix
    { hosts.local = supplied.hosts.supplied; }
  ])
);
assert fails (builtins.attrNames (start [ { invalidScope = { }; } ]));
assert fails (builtins.attrNames (start [ "not a path or attribute set" ]));
assert fails (
  builtins.attrNames (start [
    ./project/extensions/local.nix
    {
      hosts.collision = supplied.hosts.supplied // {
        fileName = "local.nix";
      };
    }
  ])
);
assert fails (
  builtins.attrNames (start [
    ./project/extensions/local.nix
    {
      hosts.collision = supplied.hosts.supplied // {
        evaluate = _: { localHosts = [ ]; };
      };
    }
  ])
);
true
