{
  description = "Home Manager configuration for user openclaw-npm";

  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs/nixos-unstable";
    nixpkgs-stable.url = "github:nixos/nixpkgs/nixos-26.11";

    home-manager = {
      url = "github:nix-community/home-manager";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    inputs@{
      home-manager,
      ...
    }:
    let
      system = "x86_64-linux";

      pkgs = (import ../../lib/pkgs.nix { inherit inputs; }).mkPkgs {
        inherit system;
        extraOverlays = [ (import ./android-emulator.nix) ];
      };
    in
    {
      homeConfigurations.openclaw-npm = home-manager.lib.homeManagerConfiguration {
        inherit pkgs;
        modules = [ ./home.nix ];
        extraSpecialArgs = { inherit inputs; };
      };
    };
}
