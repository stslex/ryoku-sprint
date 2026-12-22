{
  pkgs ? import <nixpkgs> { },
}:
pkgs.mkShell {
  nativeBuildInputs = with pkgs; [
    cargo
    rustc
    rustfmt
    clippy
    pkg-config
    sqlite
    patchelf
  ];
  buildInputs = with pkgs; [
    gtk3
    webkitgtk_4_1
    libsoup_3
    glib-networking
    dbus
  ];
  SPRINT_UI = import ./ui { inherit pkgs; };
  GIO_EXTRA_MODULES = "${pkgs.glib-networking}/lib/gio/modules";
}
