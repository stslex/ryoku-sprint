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
    webkitgtk_4_1
    gtk3
    glib-networking
    libsoup_3
    dbus
  ];
  GIO_EXTRA_MODULES = "${pkgs.glib-networking}/lib/gio/modules";
}
