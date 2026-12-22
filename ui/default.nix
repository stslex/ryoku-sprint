{ pkgs }:
let
  npm =
    name: version: hash:
    pkgs.fetchurl {
      inherit hash;
      url = "https://registry.npmjs.org/${name}/-/${name}-${version}.tgz";
    };
  react = npm "react" "19.2.5" "sha256-Hbmy9RM000k4IPJ8aLBivL48k8OLMk0emRPF/iWQwaU=";
  dom = npm "react-dom" "19.2.5" "sha256-Y1qHT5PIMKJSqA+CHGe72vfNnV3yn/ihIrvN8HnyKGA=";
  scheduler = npm "scheduler" "0.27.0" "sha256-qybONc5AMvBLeM/Fu7TP4TNY6f56VDOoqmMVw968UJU=";
  esbuild =
    if pkgs.stdenv.buildPlatform.system == "x86_64-linux" then
      pkgs.runCommand "sprint-esbuild-0.27.7"
        {
          src = pkgs.fetchurl {
            name = "esbuild-linux-x64-0.27.7.tgz";
            url = "https://registry.npmjs.org/@esbuild/linux-x64/-/linux-x64-0.27.7.tgz";
            hash = "sha256-LD62GmfxdFINPFhu8CZDBID6ks+18oXIKpBA//QTVd4=";
          };
        }
        ''
          mkdir -p "$out"
          tar xzf "$src" --strip-components=1 -C "$out" package/bin/esbuild
        ''
    else
      pkgs.buildPackages.esbuild;
in
pkgs.runCommand "sprint-settings.js" { } ''
  mkdir -p node_modules/{react,react-dom,scheduler}
  tar xzf ${react} --strip-components=1 -C node_modules/react
  tar xzf ${dom} --strip-components=1 -C node_modules/react-dom
  tar xzf ${scheduler} --strip-components=1 -C node_modules/scheduler
  cp ${./Settings.tsx} Settings.tsx
  ${esbuild}/bin/esbuild Settings.tsx --bundle --define:process.env.NODE_ENV='"production"' --minify --outfile="$out"
''
