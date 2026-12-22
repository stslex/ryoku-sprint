{
  pkgs ? import <nixpkgs> { },
}:

pkgs.rustPlatform.buildRustPackage {
  pname = "sprintctl";
  version = "0.5.0";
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
  postInstall = ''
    mkdir -p "$out/share/applications" "$out/share/ryoku"
    cp -R ${./ryoku-sprint} "$out/share/ryoku/ryoku-sprint"
    cat > "$out/share/applications/sprintctl.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=Sprint
Comment=Ryoku Sprint settings
Exec=$out/bin/sprintctl setup
Icon=view-task
Categories=Utility;ProjectManagement;
Terminal=false
EOF
  '';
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
