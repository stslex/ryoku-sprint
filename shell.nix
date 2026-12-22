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
    glib-networking
    dbus
  ];
  GIO_EXTRA_MODULES = "${pkgs.glib-networking}/lib/gio/modules";
}
