{
  pkgs ? import <nixpkgs> { },
}:

pkgs.rustPlatform.buildRustPackage {
  pname = "sprintctl";
  version = "0.7.3";
  src = pkgs.lib.fileset.toSource {
    root = ./.;
    fileset = pkgs.lib.fileset.unions [
      ./Cargo.toml
      ./Cargo.lock
      ./src
      ./ui/style.css
    ];
  };
  SPRINT_UI = import ./ui { inherit pkgs; };
  cargoLock.lockFile = ./Cargo.lock;
  nativeCheckInputs = [ pkgs.sqlite ];
  nativeBuildInputs = with pkgs; [
    pkg-config
    wrapGAppsHook3
  ];
  buildInputs = with pkgs; [
    gtk3
    webkitgtk_4_1
    libsoup_3
    glib-networking
    dbus
  ];
  postInstall = ''
        mkdir -p "$out/share/applications" "$out/share/ryoku"
        install -Dm644 ${./assets/sprint.svg} "$out/share/icons/hicolor/scalable/apps/sprintctl.svg"
        cp -R ${./ryoku-sprint} "$out/share/ryoku/ryoku-sprint"
        cat > "$out/share/applications/sprintctl.desktop" <<EOF
    [Desktop Entry]
    Type=Application
    Name=Sprint
    Comment=Ryoku Sprint settings
    Exec=$out/bin/sprintctl setup
    Icon=sprintctl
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
