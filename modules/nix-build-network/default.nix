# nix-build-network: Nix builds may download from the internet, but reach no
# service of this machine, the tailnet or a private network.
#
# Why: the Nix daemon runs fixed-output builds (downloads) on the host's own
# network, whoever asked for them. So an agent in a ligand sandbox, which has a
# network of its own, could still have a build send a request to a local service
# that trusts whoever can reach it.
#
# What it costs: a build that downloads from this machine, over the tailnet or
# from a private address fails with "connection refused". So does a download
# that talks to a server it starts itself on localhost. Ordinary builds have no
# network anyway, and what isn't a build (nix flake update, git+ssh inputs,
# substituters) isn't affected.
#
# If a download fails for this reason: `sudo iptables -vnL nix-build-out` counts
# what was refused. To try without it: `sudo systemctl stop firewall` (this opens
# everything else, too; start it again afterwards).
#
# Test (a small VM, slow without KVM): see test.nix. Used by: tin.
{ config, lib, ... }:
let
  group = "nixbld";
  private4 = [
    "10.0.0.0/8"
    "100.64.0.0/10" # tailnet
    "169.254.0.0/16"
    "172.16.0.0/12"
    "192.168.0.0/16"
  ];
  private6 = [
    "fc00::/7" # tailnet, too
    "fe80::/10"
  ];
  remove = ''
    ip46tables -D OUTPUT -m owner --gid-owner ${group} -j nix-build-out 2>/dev/null || true
    ip46tables -F nix-build-out 2>/dev/null || true
    ip46tables -X nix-build-out 2>/dev/null || true
  '';
in
{
  assertions = [
    {
      assertion = config.networking.firewall.enable && config.networking.firewall.backend == "iptables";
      message = "nix-build-network writes iptables rules: with another firewall backend it would do nothing.";
    }
  ];

  networking.firewall.extraCommands = ''
    ${remove}
    ip46tables -N nix-build-out
    # names: systemd-resolved
    iptables -w -A nix-build-out -d 127.0.0.53 -p udp --dport 53 -j RETURN
    iptables -w -A nix-build-out -d 127.0.0.53 -p tcp --dport 53 -j RETURN
    # every address of this machine goes through lo
    ip46tables -A nix-build-out -o lo -j REJECT
    ip46tables -A nix-build-out -o tailscale0 -j REJECT
    ${lib.concatMapStrings (r: "iptables -w -A nix-build-out -d ${r} -j REJECT\n") private4}
    ${lib.concatMapStrings (r: "ip6tables -w -A nix-build-out -d ${r} -j REJECT\n") private6}
    ip46tables -I OUTPUT 1 -m owner --gid-owner ${group} -j nix-build-out
  '';
  networking.firewall.extraStopCommands = remove;
}
