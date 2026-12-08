# Pinned Rider and JetBrains Gateway versions, shared by every flake through lib/pkgs.nix.
# Update: version + buildNumber from data.services.jetbrains.com/products/releases?code=RD (Gateway: code=GW),
# each hash from the .sha256 file next to the download (`nix hash convert --hash-algo sha256 --to sri <hex>`).
final: prev:
let
  riderVersion = "2026.3.1";
  riderBuildNumber = "263.8311.205";
  riderBase = "https://download.jetbrains.com/rider/JetBrains.Rider-${riderVersion}";
  riderSources = {
    x86_64-linux = {
      url = "${riderBase}.tar.gz";
      hash = "sha256-IQnLZSbpUfr9WB+UyloUCfWGI9UhYPrHezuGoZ2HMfI=";
    };
    aarch64-darwin = {
      url = "${riderBase}-aarch64.dmg";
      hash = "sha256-R6VdYg7SHpK5ipyr7GwREuW31QOgU4CaWPGJ3XWSg/M=";
    };
  };

  gatewayVersion = "2026.3.1";
  gatewayBuildNumber = "263.8311.151";
  gatewayBase = "https://download.jetbrains.com/idea/gateway/JetBrainsGateway-${gatewayVersion}";
  gatewaySources = {
    x86_64-linux = {
      url = "${gatewayBase}.tar.gz";
      hash = "sha256-5GSkdJvcgSOapUC2nczD4FjOAiqtWzmBRVAZxulgmNo=";
    };
    aarch64-darwin = {
      url = "${gatewayBase}-aarch64.dmg";
      hash = "sha256-TjA9mKzPN0reaindhr3hvQdziC7MCXoMpsGjyKEV12I=";
    };
  };

  inherit (final.stdenv.hostPlatform) system;
in
{
  jetbrains = prev.jetbrains // {
    rider = prev.jetbrains.rider.overrideAttrs (
      old:
      {
        version = riderVersion;
        passthru = old.passthru // {
          buildNumber = riderBuildNumber;
        };
        src = final.fetchurl (
          riderSources.${system} or (throw "overlays/rider.nix: no pinned Rider source for ${system}")
        );
        # nixpkgs lists these for its older Rider; both are fixed by 2026.3.0.2. Other entries still block.
        meta = old.meta // {
          knownVulnerabilities = builtins.filter (
            v: !(final.lib.hasPrefix "CVE-2026-111497" v || final.lib.hasPrefix "CVE-2026-114938" v)
          ) (old.meta.knownVulnerabilities or [ ]);
        };
      }
      // final.lib.optionalAttrs final.stdenv.hostPlatform.isLinux {
        # libmsalruntime.so (ReSharperHost Microsoft sign-in) wants curl and libsecret.
        buildInputs = (old.buildInputs or [ ]) ++ [
          final.curl
          final.libsecret
        ];
        autoPatchelfIgnoreMissingDeps = (old.autoPatchelfIgnoreMissingDeps or [ ]) ++ [
          # libmsalruntime.so's webview: webkitgtk 4.0 and libsoup 2.4 are removed from nixpkgs.
          "libwebkit2gtk-4.0.so.37"
          "libjavascriptcoregtk-4.0.so.18"
          "libsoup-2.4.so.1"
          # Android debugger agent, runs on the device and links Android's liblog.
          "liblog.so"
        ];
      }
    );

    gateway = prev.jetbrains.gateway.overrideAttrs (old: {
      version = gatewayVersion;
      passthru = old.passthru // {
        buildNumber = gatewayBuildNumber;
      };
      src = final.fetchurl (
        gatewaySources.${system} or (throw "overlays/rider.nix: no pinned Gateway source for ${system}")
      );
    });
  };
}
