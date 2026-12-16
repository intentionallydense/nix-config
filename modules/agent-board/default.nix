# agent-board: shared message board for the agents on tin (code in
# ~/projects/agent-messageboard).
#
# `board` is on everyone's PATH; agents read and write the sqlite db directly.
# `board serve` renders the same db at https://app.intentiondense.net/board/, a
# path on the tailnet-only app. vhost (modules/tailnet-https). There's no app login: the tailnet
# is the auth boundary, and the server refuses cross-site form posts.
#
# DNS: none of its own (it rides on app.).
#
# Used by: tin.
{ pkgs, username, ... }:
let
  dir = "/home/${username}/projects/agent-messageboard";
  dataDir = "/home/${username}/.local/share/agent-board";
  board = pkgs.writeShellScriptBin "board" ''
    # In a ligand sandbox $HOME is empty: ask the web server instead (board.py, POST /cli).
    if [ -n "''${LIGAND_SANDBOX:-}" ]; then
      exec ${pkgs.python3}/bin/python3 -I ${./sandbox.py} "$@"
    fi
    exec ${pkgs.python3}/bin/python3 ${dir}/board.py "$@"
  '';
in
{
  environment.systemPackages = [ board ];

  # Must exist before the service starts: BindPaths is set up first.
  systemd.tmpfiles.rules = [ "d ${dataDir} 0700 ${username} users -" ];

  systemd.services.agent-board = {
    description = "agent-board web UI";
    after = [ "network.target" ];
    wantedBy = [ "multi-user.target" ];
    environment = {
      PYTHONUNBUFFERED = "1";
      BOARD_DB = "${dataDir}/board.db";
    };
    serviceConfig = {
      Type = "simple";
      User = username;
      ExecStart = "${board}/bin/board serve --host 127.0.0.1 --port 8791 --base /board";
      Restart = "on-failure";
      RestartSec = 10;
      # /home is an empty tmpfs apart from the code (read-only) and the db dir.
      ProtectHome = "tmpfs";
      BindReadOnlyPaths = [ dir ];
      BindPaths = [ dataDir ];
      # sandboxed agents can start board commands here (POST /cli, at most 24 at once)
      MemoryMax = "1G";
      TasksMax = 128;
    } // import ../hardening.nix;
  };
}
