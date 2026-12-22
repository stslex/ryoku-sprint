{
  pkgs ? import <nixpkgs> { },
}:

pkgs.rustPlatform.buildRustPackage {
  pname = "sprintctl";
  version = "0.4.0";
  src = pkgs.lib.fileset.toSource {
    root = ./.;
    fileset = pkgs.lib.fileset.unions [
      ./Cargo.toml
      ./Cargo.lock
      ./src
    ];
  };
  cargoLock.lockFile = ./Cargo.lock;
  nativeCheckInputs = [ pkgs.sqlite ];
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
  preFixup = ''
    gappsWrapperArgs+=(--prefix PATH : "${
      pkgs.lib.makeBinPath [
        pkgs.sqlite
        pkgs.git
        pkgs.curl
        pkgs.procps
      ]
    }")
  '';
  meta.mainProgram = "sprintctl";
}
