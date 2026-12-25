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
      checks = eachLinux (system: let
        pkgs = nixpkgs.legacyPackages.${system};
        inherit (self.packages.${system}) sprintctl;
      in {
        inherit sprintctl;
        launcher = pkgs.runCommand "sprint-launcher-check" {
          nativeBuildInputs = [ pkgs.desktop-file-utils (pkgs.lib.getBin pkgs.librsvg) ];
        } ''
          desktop-file-validate ${sprintctl}/share/applications/sprintctl.desktop
          rsvg-convert -w 64 -h 64 ${sprintctl}/share/icons/hicolor/scalable/apps/sprintctl.svg > "$out"
        '';
      });
      homeManagerModules.default = { pkgs, ... }: let
        package = self.packages.${pkgs.stdenv.hostPlatform.system}.sprintctl;
      in {
        home.packages = [ package ];
        home.file.".local/bin/sprintctl".source = "${package}/bin/sprintctl";
        xdg.dataFile."applications/sprintctl.desktop".source =
          "${package}/share/applications/sprintctl.desktop";
        xdg.dataFile."icons/hicolor/scalable/apps/sprintctl.svg".source =
          "${package}/share/icons/hicolor/scalable/apps/sprintctl.svg";
      };
    };
}
