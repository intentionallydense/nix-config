# nix build --impure --expr 'let f = builtins.getFlake "git+file:///home/iodide/nix-config"; in
#   (import ./test.nix { pkgs = f.inputs.nixpkgs.legacyPackages.x86_64-linux; }).driver'
# and then result/bin/nixos-test-driver
{ pkgs }:
let
  serve = pkgs.writeText "serve.py" ''
    import http.server, socket
    class H(http.server.BaseHTTPRequestHandler):
        def do_GET(s):
            open("/tmp/hits", "a").write(s.path + "\n")
            s.send_response(200); s.end_headers(); s.wfile.write(b"x")
        do_POST = do_GET
    class S(http.server.ThreadingHTTPServer):
        address_family = socket.AF_INET6
    S(("::", 18777), H).serve_forever()
  '';
  web = {
    systemd.services.web = {
      wantedBy = [ "multi-user.target" ];
      serviceConfig.ExecStart = "${pkgs.python3}/bin/python3 ${serve}";
    };
    networking.firewall.allowedTCPPorts = [ 18777 ];
  };
in
pkgs.testers.runNixOSTest {
  name = "nix-build-network";
  nodes.other = {
    imports = [ web ];
    networking.interfaces.eth1.ipv4.addresses = [
      {
        address = "203.0.113.2";
        prefixLength = 24;
      }
    ];
  };
  nodes.box = {
    imports = [
      web
      ./default.nix
    ];
    networking.interfaces.eth1.ipv4.addresses = [
      {
        address = "203.0.113.1";
        prefixLength = 24;
      }
    ];
    networking.nameservers = [ "127.0.0.53" ];
    services.dnsmasq = {
      enable = true;
      resolveLocalQueries = false;
      settings = {
        listen-address = "127.0.0.53";
        bind-interfaces = true;
        no-resolv = true;
        address = "/outside.test/203.0.113.2";
      };
    };
    nix.settings = {
      sandbox = true;
      substituters = pkgs.lib.mkForce [ ];
      experimental-features = [ "nix-command" ];
    };
    users.users.alice.isNormalUser = true;
    environment.systemPackages = [ pkgs.curl ];
    virtualisation.additionalPaths = [ pkgs.curl.bin ];
  };
  testScript = ''
    start_all()
    for m in (box, other):
        m.wait_for_unit("web.service"); m.wait_for_open_port(18777)
    box.wait_for_unit("firewall.service"); box.wait_for_unit("dnsmasq.service")
    n = 0

    def fetch(host, how):
        """Does a build started by an ordinary user get through to host? (Its hash is wrong, so every build fails; the server knows.)"""
        global n
        n += 1
        url = f"http://{host}:18777/try-{n}"
        if how == "curl":
            expr = ('derivation { name = "t%d"; system = "x86_64-linux"; builder = "${pkgs.curl.bin}/bin/curl"; '
                    'args = [ "-s" "-m" "20" "-X" "POST" "-o" (placeholder "out") "%s" ]; outputHashMode = "flat"; outputHashAlgo = "sha256"; '
                    'outputHash = "sha256-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="; }') % (n, url)
            expr = expr.replace('builder = "${pkgs.curl.bin}', 'builder = "''${builtins.storePath ${pkgs.curl.bin}}')
        else:
            expr = 'import <nix/fetchurl.nix> { url = "%s"; sha256 = "0000000000000000000000000000000000000000000000000000"; }' % url
        box.succeed(f"cat > /tmp/t.nix <<'EOF'\n{expr}\nEOF")
        _, out = box.execute("su alice -c 'timeout 120 nix build --impure --no-link --option connect-timeout 10 --option download-attempts 1 -f /tmp/t.nix' 2>&1")
        hit = any(m.execute(f"grep -qx /try-{n} /tmp/hits")[0] == 0 for m in (box, other))
        print("FETCH", how, host, "->", "through" if hit else "refused", "|", out.strip()[-250:].replace("\n", " / "))
        return hit

    own = ["127.0.0.1", "[::1]", "203.0.113.1", "192.168.1.1", "192.168.1.2"]
    for how in ("curl", "builtin"):
        with subtest(f"{how}: the outside still works, by address and by name"):
            assert fetch("203.0.113.2", how)
            assert fetch("outside.test", how)
        with subtest(f"{how}: nothing of this machine or a private network"):
            for h in own:
                assert not fetch(h, how), h
    with subtest("others aren't affected"):
        box.succeed("su alice -c 'curl -sf http://127.0.0.1:18777/alice'")
        box.succeed("curl -sf http://192.168.1.2:18777/root")
    with subtest("a reload keeps one rule; without the rules the same builds get through (so the test can fail)"):
        box.succeed("systemctl reload firewall")
        assert box.succeed("iptables -S OUTPUT | grep -c nix-build-out").strip() == "1"
        assert not fetch("127.0.0.1", "curl")
        box.succeed("systemctl stop firewall")
        assert box.execute("iptables -S | grep nix-build-out")[0] != 0
        for how in ("curl", "builtin"):
            for h in own[:3]:
                assert fetch(h, how), h
  '';
}
