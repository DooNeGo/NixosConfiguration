{
  lib,
  pkgs,
  tunnels,
}:
let
  tags = builtins.attrNames tunnels;
  activeTags = lib.filter (tag: tunnels.${tag}.processNames != [ ]) tags;
  lanes = lib.filter (lane: builtins.elem lane.tag activeTags) (
    lib.imap1 (index: tag: {
      inherit tag index;
      interface = "sbproc${toString index}";
      mark = directMark + index;
      table = 51830 + index;
      address4 = "172.20.${toString index}.1/30";
      address6 = "fd67:${toString index}::1/126";
    }) tags
  );
  directMark = 21299200;
  # nixpkgs wrappers run the real binary as ".name-wrapped", so every name also matches that.
  rules = lib.concatMap (
    lane:
    lib.concatMap (name: [
      {
        inherit name;
        value = lane.mark;
      }
      {
        name = ".${name}-wrapped";
        value = lane.mark;
      }
    ]) tunnels.${lane.tag}.processNames
  ) lanes;
  rulesFile = (pkgs.formats.json { }).generate "sing-box-process-marks.json" (
    builtins.listToAttrs rules
  );
  object = pkgs.runCommand "sing-box-process-policy.o" { } ''
    ${lib.getExe' pkgs.llvmPackages.clang-unwrapped "clang"} -O2 -g -target bpf \
      -I${pkgs.linuxHeaders}/include -I${pkgs.libbpf}/include \
      -c ${./process-policy.bpf.c} -o "$out"
  '';
  loader = lib.concatStringsSep " " [
    "${pkgs.python3}/bin/python3"
    "${./process-policy.py}"
    "--bpftool ${lib.getExe' pkgs.bpftools "bpftool"}"
    "--cgroup /sys/fs/cgroup"
    "--pin-directory /sys/fs/bpf/sing-box-router"
  ];
in
{
  inherit lanes directMark;
  enabled = lanes != [ ];
  uniqueNames = builtins.length rules == builtins.length (lib.unique (map (rule: rule.name) rules));
  service = {
    description = "Install sing-box process routing policy";
    wantedBy = [ "multi-user.target" ];
    after = [ "nftables.service" ];
    before = [
      "network-pre.target"
      "sing-box.service"
    ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = "${loader} --object ${object} --rules ${rulesFile} start";
      ExecStop = "${loader} stop";
    };
  };
}
