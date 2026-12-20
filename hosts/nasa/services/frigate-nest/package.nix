{
  buildGoModule,
  fetchFromGitHub,
  fetchurl,
}:

buildGoModule {
  pname = "go2rtc-nest";
  version = "1.10.0";
  src = fetchFromGitHub {
    owner = "AlexxIT";
    repo = "go2rtc";
    rev = "e220416fd477324be6d4e85491b1b2903a8bf4ee"; # v1.10.0
    hash = "sha256-Z39GfKxBGPvcOU2Adfu+LL29eb0+z2zW5KKg1Y7edtQ=";
  };
  vendorHash = "sha256-wnEh1w2/G+vVtc/9upayIV5EhzTQdJ2FoZp3E4hm/5M=";

  # go2rtc PR #2351: re-arm the Nest session extension timer, keep per-stream
  # state separate and bound the renewal frequency. Remove once released.
  patches = [
    (fetchurl {
      url = "https://github.com/AlexxIT/go2rtc/commit/0847868fb568801693b9294ae10001b772f341e4.patch";
      hash = "sha256-OLU6V7dkm9YQYN20nV9jB+ZaEnOv0L/aVfPH7bC7YAM=";
    })
    (fetchurl {
      url = "https://github.com/AlexxIT/go2rtc/commit/5fa15e74aa5660d794af837fe1d417428ecf7494.patch";
      hash = "sha256-G2HXkksdRZhO5vnVLLKaDNYE+WQMKGS7lVS+diPEi4k=";
    })
    # Temporary root-cause diagnostics; never log raw Google or Pion errors.
    ./renewal-diagnostics.patch
    # Only the media inactivity watchdog from go2rtc PR #2516, adapted to
    # use Pion packet statistics and back off across silent sessions.
    ./media-inactivity-watchdog.patch
  ];

  env.CGO_ENABLED = 0;
  subPackages = [ "." ];
  ldflags = [
    "-s"
    "-w"
  ];
  checkPhase = ''
    runHook preCheck
    go test ./pkg/nest
    runHook postCheck
  '';
  meta.mainProgram = "go2rtc";
}
