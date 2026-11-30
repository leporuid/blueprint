{ lib }:
rec {
  /**
    Apply `f` to `path` if it exists, returning an empty attribute set otherwise.

    # Type

    ```
    optionalPathAttrs :: Path -> (Path -> AttrSet) -> AttrSet
    ```

    # Arguments

    path
    : The filesystem path to check.

    f
    : Function called with `path` when it exists.
  */
  optionalPathAttrs = path: f: lib.optionalAttrs (builtins.pathExists path) (f path);

  /**
    Import `path` with `args` if it exists, returning an empty attribute set otherwise.

    # Type

    ```
    tryImport :: Path -> AttrSet -> AttrSet
    ```

    # Arguments

    path
    : The Nix file to import.

    args
    : The attribute set passed to the imported expression.
  */
  tryImport = path: args: optionalPathAttrs path (path: import path args);

  /**
    Map every `.toml` file in `path` to a name -> { path, type } attribute set.

    Names are derived from the basename without the `.toml` extension.

    # Type

    ```
    importTomlFilesAt :: Path -> (AttrSet -> AttrSet) -> AttrSet
    ```

    # Arguments

    path
    : The directory to scan.

    fn
    : Callback that receives the resulting attribute set.
  */
  importTomlFilesAt =
    path: fn:
    let
      entries = builtins.readDir path;

      # Get paths to toml files, where the name is the basename of the file without the .toml extension
      nixPaths = builtins.removeAttrs (lib.mapAttrs' (
        name: type:
        let
          nixName = builtins.match "(.*)\\.toml" name;
        in
        {
          name = if type == "directory" || nixName == null then "__junk" else (builtins.head nixName);
          value = {
            path = path + "/${name}";
            type = type;
          };
        }
      ) entries) [ "__junk" ];
    in
    lib.optionalAttrs (builtins.pathExists path) (fn nixPaths);

  /**
    Map Nix files and directories in `path` to a name -> { path, type } attribute set.

    Directories are included as-is. Regular `.nix` files are keyed by their
    basename without the `.nix` extension and take precedence over a directory
    with the same name.

    # Type

    ```
    importDir :: Path -> (AttrSet -> AttrSet) -> AttrSet
    ```

    # Arguments

    path
    : The directory to scan.

    fn
    : Callback that receives the resulting attribute set.
  */
  importDir =
    path: fn:
    let
      entries = builtins.readDir path;

      # Get paths to directories
      onlyDirs = lib.filterAttrs (_name: type: type == "directory") entries;
      dirPaths = lib.mapAttrs (name: type: {
        path = path + "/${name}";
        inherit type;
      }) onlyDirs;

      # Get paths to nix files, where the name is the basename of the file without the .nix extension
      nixPaths = builtins.removeAttrs (lib.mapAttrs' (
        name: type:
        let
          nixName = builtins.match "(.*)\\.nix" name;
        in
        {
          name = if type == "directory" || nixName == null then "__junk" else (builtins.head nixName);
          value = {
            path = path + "/${name}";
            type = type;
          };
        }
      ) entries) [ "__junk" ];

      # Have the nix files take precedence over the directories
      combined = dirPaths // nixPaths;
    in
    lib.optionalAttrs (builtins.pathExists path) (fn combined);

  /**
    Extract just the `path` value from an attribute set of `{ path, type }` entries.

    Useful as the callback for `importDir` when only the path is needed.

    # Type

    ```
    entriesPath :: AttrSet -> AttrSet
    ```
  */
  entriesPath = lib.mapAttrs (_name: { path, type }: path);

  /**
    Prefix every key of an attribute set with `prefix`.

    # Type

    ```
    withPrefix :: String -> AttrSet -> AttrSet
    ```

    # Arguments

    prefix
    : String prepended to each key.
  */
  withPrefix =
    prefix:
    lib.mapAttrs' (
      name: value: {
        name = "${prefix}${name}";
        value = value;
      }
    );

  /**
    Filter an attribute set of derivations to those that support `system`.

    Derivations without `meta.platforms` are kept unconditionally.

    # Type

    ```
    filterPlatforms :: String -> AttrSet -> AttrSet
    ```

    # Arguments

    system
    : The platform to keep packages for.

    attrs
    : The attribute set of derivations to filter.
  */
  filterPlatforms =
    system: attrs:
    lib.filterAttrs (
      _: x:
      if (x.meta.platforms or [ ]) == [ ] then
        true # keep every package that has no meta.platforms
      else
        lib.elem system x.meta.platforms
    ) attrs;
}
