{
  description = "Sprint for the Ryoku status bar";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs = { self, nixpkgs }:
    let
      eachLinux = nixpkgs.lib.genAttrs [ "x86_64-linux" "aarch64-linux" ];
    in {
      packages = eachLinux (system: let
        pkgs = nixpkgs.legacyPackages.${system};
        sprintctl = import ./default.nix { inherit pkgs; };
      in {
        inherit sprintctl;
        default = sprintctl;
      });
      devShells = eachLinux (system: {
        default = import ./shell.nix { pkgs = nixpkgs.legacyPackages.${system}; };
      });
      checks = eachLinux (system: {
        inherit (self.packages.${system}) sprintctl;
      });
      homeManagerModules.default = { pkgs, ... }: {
        home.packages = [ self.packages.${pkgs.stdenv.hostPlatform.system}.sprintctl ];
        home.file.".local/bin/sprintctl".source =
          "${self.packages.${pkgs.stdenv.hostPlatform.system}.sprintctl}/bin/sprintctl";
      };
    };
}
