# personal-app with its own user, tried in a VM with made-up data. Not part of the
# system; run by hand (tin has no /dev/kvm, so it takes some minutes):
#   nix build --impure --expr 'let f = builtins.getFlake (toString ./.); in (import ./tests/personal-app.nix {
#     pkgs = import f.inputs.nixpkgs { system = "x86_64-linux"; }; sops-nix = f.inputs.sops-nix; appSrc = /path/to/personal-app; }).driver'
#   ./result/bin/nixos-test-driver
{ pkgs, sops-nix, appSrc }:
let
  key = pkgs.runCommand "key" { nativeBuildInputs = [ pkgs.openssh ]; } "mkdir $out; ssh-keygen -q -t ed25519 -N '' -f $out/k";
  username = "iodide";
  certs = pkgs.runCommand "cert" { nativeBuildInputs = [ pkgs.openssl ]; } ''
    mkdir $out; cd $out
    openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -keyout key.pem -out cert.pem \
      -subj /CN=app.intentiondense.net -addext subjectAltName=DNS:app.intentiondense.net,DNS:tools.intentiondense.net
  '';
  addr = v4: v6: {
    networking.interfaces.eth1.ipv4.addresses = pkgs.lib.mkForce [ { address = v4; prefixLength = 10; } ];
    networking.interfaces.eth1.ipv6.addresses = pkgs.lib.mkForce [ { address = v6; prefixLength = 48; } ];
    networking.hosts = {
      "100.65.236.26" = [ "app.intentiondense.net" "tools.intentiondense.net" ];
      "fd7a:115c:a1e0::635:ec1b" = [ "app.intentiondense.net" "tools.intentiondense.net" ];
    };
    security.pki.certificateFiles = [ "${certs}/cert.pem" ];
    environment.systemPackages = [ pkgs.curl pkgs.git ];
  };
in
pkgs.testers.runNixOSTest {
  name = "personal-app";
  node.pkgsReadOnly = false;
  node.specialArgs = { inherit username; };
  nodes.tin = { lib, config, ... }: let t3 = pkgs.writeShellScript "t3" "exec ${pkgs.python3}/bin/python3 ${./fake-t3.py} \"$@\""; in {
    imports = [
      (addr "100.65.236.26" "fd7a:115c:a1e0::635:ec1b")
      sops-nix.nixosModules.sops
      ../modules/personal-app
      ../modules/tailnet-https
      ../modules/grokbot-reading
    ];
    personal-app.deployKeys = [ { from = "100.117.80.38"; key = lib.fileContents "${key}/k.pub"; } ];
    virtualisation.memorySize = 2048;
    virtualisation.diskSize = 4096;
    networking.firewall.enable = false;
    users.users.${username} = { isNormalUser = true; homeMode = "0700"; };
    users.users.grokbot = { isSystemUser = true; group = "grokshare"; };
    users.groups.grokshare = { };
    services.openssh.enable = true;
    services.nginx.enable = true;
    # Secrets and certificates without sops or ACME.
    sops = { validateSopsFiles = false; defaultSopsFile = "/dev/null"; age.sshKeyPaths = [ "/etc/ssh/ssh_host_ed25519_key" ]; };
    system.activationScripts.setupSecrets = lib.mkForce "";
    systemd.services.personal-app.serviceConfig.LoadCredential = lib.mkForce "apns_key:${pkgs.writeText "k" "made-up key"}";
    security.acme = { acceptTerms = true; defaults.email = "a@example.org"; certs = lib.mkForce { }; };
    services.nginx.virtualHosts = lib.genAttrs [ "photos.intentiondense.net" "music.intentiondense.net" "app.intentiondense.net" "tools.intentiondense.net" "ligand.intentiondense.net" "books.intentiondense.net" "previews" ] (_: {
      useACMEHost = lib.mkForce null;
      sslCertificate = "${certs}/cert.pem";
      sslCertificateKey = "${certs}/key.pem";
    });
    # The heavy parts aren't what is tried here.
    nixpkgs.overlays = [ (_: prev: { whisper-cpp = prev.hello; }) ];
    # Just enough of T3 Code: the command that makes codes and lists sign-ins, and the sign-in itself.
    systemd.services.t3 = {
      wantedBy = [ "multi-user.target" ];
      serviceConfig = { User = username; ExecStart = "${pkgs.python3}/bin/python3 ${./fake-t3.py} serve"; StateDirectory = "t3"; };
    };
    # What tin has before the rebuild.
    systemd.services.old-home = {
      wantedBy = [ "personal-app-setup.service" ];
      before = [ "personal-app-setup.service" ];
      unitConfig.ConditionPathExists = "!/home/${username}/personal-app";
      serviceConfig = { Type = "oneshot"; RemainAfterExit = true; User = username; };
      script = ''
        mkdir -p ~/.t3/userdata ~/.t3/runtime/versions/9; ln -s ${t3} ~/.t3/runtime/versions/9/t3; echo '{"serverVersion":"9","origin":"http://100.65.236.26:3773"}' > ~/.t3/userdata/server-runtime.json
        mkdir -p ~/personal-app/{data/{health,push,ask,usage,gpu/queue/mica/old,drop/d1,camera/{outbox,photos/p1},articles},voice-notes,models}
        cd ~/personal-app
        cp -r --no-preserve=mode ${appSrc}/{server,web,tools} .
        echo private > data/health/canary; echo old-key > data/push/AuthKey.p8
        echo '{"pushed_at":"2026-12-17T00:00:00+00:00"}' > data/usage/old.json
        echo '{}' > data/gpu/queue/mica/old/job.json; touch data/gpu/queue/mica/old/done
        echo '{"id":"d1","file":"a.txt"}' > data/drop/d1/DROP.json; echo hi > data/drop/d1/a.txt
        ln -s /etc/hosts data/planted_symlink_in_old_home
        chmod 700 data/drop/d1
      '';
    };
  };
  nodes.phone = { ... }: { imports = [ (addr "100.99.183.97" "fd7a:115c:a1e0::2") ]; };
  nodes.weft = { ... }: { imports = [ (addr "100.117.80.38" "fd7a:115c:a1e0::3") ]; };

  testScript = ''
    url = "https://app.intentiondense.net"
    def code(m, path, *a, user="root"):
        return m.succeed(f"su -s /bin/sh {user} -c \"curl -s -o /dev/null -w '%{{http_code}}' {' '.join(a)} {url}{path}\" || true").strip()
    def iodide(c): return tin.succeed(f"su -s /bin/sh ${username} -c '{c}'")
    def iodide_fails(c): return tin.fail(f"su -s /bin/sh ${username} -c '{c}'")

    start_all()
    tin.wait_for_unit("personal-app.service", timeout=1800)
    tin.wait_for_unit("nginx.service", timeout=600)
    phone.wait_for_unit("multi-user.target", timeout=1800)
    weft.wait_for_unit("multi-user.target", timeout=1800)

    with subtest("no circles in the start order"):
        tin.fail("journalctl -b -o cat | grep -i 'ordering cycle'")
    with subtest("the phone gets in, over both addresses, and user mounts redirect to tools."):
        phone.wait_until_succeeds(f"curl -sf {url}/api/health", timeout=300)
        phone.succeed(f"curl -sf -6 {url}/api/usage | grep -q old")
        phone.succeed(f"curl -sf {url}/ | grep -qi html")
        hdrs = phone.succeed(f"curl -sI {url}/forecasts/")
        assert "301" in hdrs.splitlines()[0] and "https://tools.intentiondense.net/forecasts/" in hdrs, hdrs
    with subtest("programs on tin don't"):
        for p in ("/", "/api/health", "/api/ask", "/api/voice-notes", "/api/agents", "/api/suggestions", "/api/notify"):
            for v in ("-4", "-6"):
                assert code(tin, p, v, user="${username}") == "403", (p, v, code(tin, p, v))
        iodide_fails("curl -sf --unix-socket /run/personal-app.sock http://x/api/health")
        tin.fail("curl -sf http://127.0.0.1:8796/")
    with subtest("but can post the two things they need"):
        r = iodide(f"curl -s -X POST -H \"X-Personal-App: 1\" -H \"Content-Type: application/json\" -d \"{{}}\" -w \" %{{http_code}}\" {url}/api/notify")
        assert not r.endswith("403") and "header" not in r, r
        assert code(tin, "/api/health", "-X", "POST", user="${username}") == "403"
    with subtest("the folders"):
        for p in ("/var/lib/personal-app", "/var/lib/personal-app/data/health/canary"):
            iodide_fails(f"ls {p}")
        tin.succeed("grep -q private /var/lib/personal-app/data/health/canary")
        tin.fail("ls /var/lib/personal-app/data/push/AuthKey.p8")
        tin.fail("ls -la /var/lib/personal-app/data/planted_symlink_in_old_home")
        tin.succeed("grep -q old-key /home/${username}/personal-app/data/push/AuthKey.p8")  # the way back
        iodide("cat /srv/app-tray/drop/d1/a.txt && rm -r /srv/app-tray/drop/d1")
        iodide("touch /srv/app-tray/gpu/queue/mica/old/progress.log && echo {} > /srv/app-tray/usage/tin.json")
        iodide_fails("mv /srv/app-tray/drop /srv/app-tray/other")
        iodide_fails("mv /srv/app-tray/gpu/queue /srv/app-tray/gpu/other")
        iodide_fails("touch /var/lib/personal-app-code/current/server/app.py")
        tin.fail("su -s /bin/sh personal-app -c 'touch /var/lib/personal-app-code/current/server/app.py'")
        phone.succeed(f"curl -sf {url}/api/usage | grep -q tin")
    with subtest("what the app makes in the tray, the user can take away"):
        phone.succeed(f"echo new > /tmp/n.txt; curl -sf -X POST -H 'X-Personal-App: 1' -H 'X-Filename: n.txt' --data-binary @/tmp/n.txt {url}/api/drop")
        iodide("grep -q new /srv/app-tray/drop/*/n.txt && rm -r /srv/app-tray/drop/*")
    with subtest("a link planted in the tray leads nowhere"):
        iodide("ln -s /var/lib/personal-app/data/health/canary /srv/app-tray/gpu/queue/mica/old/progress.log.out")
        iodide("ln -s /var/lib/personal-app/data/health/canary /srv/app-tray/usage/evil.json")
        phone.fail(f"curl -sf {url}/api/gpu/jobs/old/files/progress.log.out?agent=mica | grep private")
        assert "private" not in phone.succeed(f"curl -s {url}/api/usage")
        iodide("rm /srv/app-tray/usage/evil.json")
    with subtest("grokbot's copy of the reading list and suggestions"):
        for _ in range(2):  # the second run meets what the first one made
            tin.succeed("systemctl start reading-export.service")
        tin.succeed("su -s /bin/sh grokbot -c 'cat /srv/grokbot/share/reading-list/reading-list.json && ls /srv/grokbot/share/reading-list/text'")
        tin.fail("su -s /bin/sh grokbot -c 'touch /srv/grokbot/share/reading-list/text/x'")
        tin.succeed("""su -s /bin/sh grokbot -c 'echo "{\\"articles\\":[{\\"url\\":\\"https://example.com/a\\",\\"why\\":\\"good\\"}]}" > /srv/grokbot/share/reading-suggestions/2026-12-17.json && touch -d "5 minutes ago" /srv/grokbot/share/reading-suggestions/2026-12-17.json && ln -s /var/lib/personal-app/data/health/canary /srv/grokbot/share/reading-suggestions/2026-12-18.json'""")
        tin.succeed("systemctl start reading-import.service")
        phone.succeed(f"curl -sf {url}/api/suggestions | grep -q 'https://example.com/a'")
        assert "private" not in phone.succeed(f"curl -sf {url}/api/suggestions")
    with subtest("deploys"):
        weft.succeed("install -m 600 ${key}/k /root/k")
        ssh = "ssh -i /root/k -o BatchMode=yes -o StrictHostKeyChecking=no personal-app-deploy@100.65.236.26"
        weft.succeed("cp -r --no-preserve=mode ${appSrc} /root/a && cd /root/a && git init -q -b master && git config user.email a@b && git config user.name a && echo hello > web/new.txt && git add -A && git commit -qm one")
        push = "cd /root/a && GIT_SSH_COMMAND='ssh -i /root/k -o BatchMode=yes -o StrictHostKeyChecking=no' git push personal-app-deploy@100.65.236.26:app master 2>&1"
        out = weft.execute(push)[1]; assert "live: " in out, out
        phone.succeed(f"curl -sf {url}/new.txt | grep -q hello")
        good = weft.succeed(f"{ssh} status")
        weft.succeed("cd /root/a && sed -i '1i raise SystemExit(3)' server/app.py && git commit -qam broken")
        out = weft.execute(push)[1]; assert "did not come up" in out, out
        phone.succeed(f"curl -sf {url}/api/health")
        weft.succeed("cd /root/a && echo '(((' > server/lists.py && git commit -qam syntax")
        weft.execute(push); phone.succeed(f"curl -sf {url}/api/health")
        assert weft.succeed(f"{ssh} status").splitlines()[0] == good.splitlines()[0]
        for c in ("id", "cat /etc/passwd", "git-receive-pack /etc"): weft.fail(f"{ssh} '{c}'")
        tin.fail("ssh -i ${key}/k -o BatchMode=yes -o StrictHostKeyChecking=no personal-app-deploy@127.0.0.1 status")
    with subtest("Ask's sign-in renews itself"):
        tin.wait_for_unit("t3.service")
        for n in (1, 2):
            iodide("$(systemctl --user --global cat personal-app-signin-code | sed -n s/ExecStart=//p)")
            assert iodide("cat /var/lib/t3/sessions.json").count("sessionId") == 1
            iodide_fails("cat /var/lib/personal-app/data/ask/credential.json")
            tin.succeed(f"grep -q token-{n} /var/lib/personal-app/data/ask/credential.json")
        tin.succeed("touch /var/lib/t3/refuse")
        iodide_fails("$(systemctl --user --global cat personal-app-signin-code | sed -n s/ExecStart=//p)")
        tin.succeed("grep -q token-2 /var/lib/personal-app/data/ask/credential.json")
        assert iodide("cat /var/lib/t3/sessions.json").count("sessionId") == 1
        tin.succeed("rm -f /var/lib/t3/refuse /srv/app-tray/signin/*")
        iodide("ln -s /var/lib/personal-app/data/health/canary /srv/app-tray/signin/code")
        tin.wait_until_succeeds("[ ! -L /srv/app-tray/signin/code ] && [ -f /srv/app-tray/signin/err ]", timeout=15)
        tin.fail("journalctl -u t3.service -o cat | grep -q private")
    with subtest("a reboot doesn't copy again"):
        tin.succeed("echo newer > /var/lib/personal-app/data/health/canary")
        tin.shutdown(); tin.start()
        tin.wait_for_unit("personal-app.service", timeout=1800)
        tin.succeed("grep -q newer /var/lib/personal-app/data/health/canary")
        iodide("ls /srv/app-tray/usage/tin.json")
        phone.wait_until_succeeds(f"curl -sf {url}/api/health", timeout=300)
  '';
}
