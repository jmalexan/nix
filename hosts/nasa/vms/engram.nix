{ pkgs }:
pkgs.stdenvNoCC.mkDerivation rec {
  pname = "engram";
  version = "3.7.2";

  src = pkgs.fetchurl {
    url = "https://github.com/Gentleman-Programming/engram/releases/download/v${version}/engram_${version}_linux_amd64.tar.gz";
    hash = "sha256-jbnV2xwVdLi4MKrE/76GwCQBSu1rmj8EBqwzYaFSzfA=";
  };

  sourceRoot = ".";
  installPhase = ''
    install -Dm755 engram "$out/bin/engram"
  '';

  doInstallCheck = true;
  installCheckPhase = ''
    export HOME="$TMPDIR/home"
    mkdir -p "$HOME"
    "$out/bin/engram" save "Trial" "shared handoff" --project first
    "$out/bin/engram" search handoff --project first | grep -F "shared handoff"
    if "$out/bin/engram" search handoff --project second | grep -F "shared handoff"; then
      exit 1
    fi
  '';

  meta.platforms = [ "x86_64-linux" ];
}
