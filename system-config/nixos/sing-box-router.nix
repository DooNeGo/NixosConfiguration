{ config, ... }:
{
  imports = [ ./sing-box.nix ];

  # TEMP: debug prints the Tailscale login URL of the embedded node; remove after logging in.
  #services.sing-box.settings.log.level = lib.mkForce "debug";

  services.sing-box-router.tunnels = {
    awg = {
      type = "amneziawg";
      domainSuffixes = [
        "aistudio.google.com"
        "gemini.google.com"
        "googleapis.com"
        "openai.com"
        "chatgpt.com"
        "muse.ai"
        "jetbrains.com"
        "swagger.io"
        "bing.com"
        "microsoft.com"
        "protondb.com"
        "protondb.pages.dev"
      ];
      processNames = [
        "codex"
        "chrome"
        #"firefox"
      ];
      configFile = config.age.secrets.awg-main.path;
      credentialSource = config.age.secrets.awg-main.file;
    };
    credits = {
      type = "vless";
      domainSuffixes = [
        "gitlab.credits.com"
        "mobileapi-stage.credits.com"
        "chats-stage.credits.com"
        "web-wallet-stage.credits.com"
      ];
      configFile = config.age.secrets.vless-credits.path;
    };
    tailnet-exit = {
      type = "tailscale";
      domainSuffixes = [
        "claude.ai"
        "claide.com"
        "anthropic.com"
        "claudeusercontent.com"
      ];
      processNames = [
        "claude"
      ];
      hostname = "nixos-sing-box";
      stateDirectory = "tailscale-router";
      exitNode = "mac-high-sierra";
    };
  };
  age.secrets = {
    awg-main = {
      file = ../../secrets/awg-main.age;
      path = "/etc/sing-box/main-awg.conf";
    };
    vless-credits = {
      file = ../../secrets/vless-credits.age;
      path = "/etc/sing-box/credits-credential";
    };
  };
}
