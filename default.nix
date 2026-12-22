{ pkgs ? import <nixpkgs> { } }:

pkgs.rustPlatform.buildRustPackage {
  pname = "sprintctl";
  version = "0.2.0";
  src = pkgs.lib.fileset.toSource {
    root = ./.;
    fileset = pkgs.lib.fileset.unions [
      ./Cargo.toml
      ./Cargo.lock
      ./src
    ];
  };
  cargoLock.lockFile = ./Cargo.lock;
  nativeBuildInputs = with pkgs; [
    pkg-config
    wrapGAppsHook3
  ];
  buildInputs = with pkgs; [
    webkitgtk_4_1
    gtk3
    glib-networking
    libsoup_3
    dbus
    gst_all_1.gst-plugins-base
  ];
  meta.mainProgram = "sprintctl";
}
