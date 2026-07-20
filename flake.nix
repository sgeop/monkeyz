{
  description = "Zig dev environment";

  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs/nixos-unstable";
    systems.url = "github:nix-systems/default";
    zig = {
      url = "github:silversquirl/zig-flake";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    zls = {
      url = "github:zigtools/zls";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.zig-flake.follows = "zig";
    };
  };

  outputs =
    {
      nixpkgs,
      zig,
      ...
    }:
    let
      forAllSystems =
        f:
        builtins.mapAttrs (system: pkgs: f pkgs zig.packages.${system}.zig_0_16_0) nixpkgs.legacyPackages;
      # eachSystem = nixpkgs.lib.getAttrs (import systems);
      # pkgs = import inputs.nixpkgs { inherit system; };
      # zig = inputs.zig.packages.${system}."0.16.0";
      # zls = inputs.zls.packages.${system}.zls.overrideAttrs (old: {
      #   nativeBuildInputs = [ zig ];
      # });
    in
    {
      devShells = forAllSystems (
        pkgs: zig: {
          default = pkgs.mkShell {
            packages = [
              zig
              zig.zls
            ];

            shellHook = ''
              echo "Zig version: $(zig version)
              echo "ZLS version: $(zls --version)
            '';
          };
        }
      );
    };
}
