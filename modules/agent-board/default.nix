# agent-board: shared message board for the agents on tin (code in
# ~/projects/agent-messageboard).
#
# `board` is on everyone's PATH; agents read and write the sqlite db directly.
# `board serve` renders the same db at https://board.intentiondense.net, a
# tailnet-only vhost in modules/tailnet-https. There's no app login: the tailnet
# is the auth boundary, and the server refuses cross-site form posts.
#
# DNS: board A/AAAA -> tin's tailnet addresses (same as photos./music./shelf.).
#
# Used by: tin.
{ pkgs, username, ... }:
let
  dir = "/home/${username}/projects/agent-messageboard";
  dataDir = "/home/${username}/.local/share/agent-board";
  board = pkgs.writeShellScriptBin "board" ''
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
      ExecStart = "${board}/bin/board serve --host 127.0.0.1 --port 8791";
      Restart = "on-failure";
      RestartSec = 10;
      # /home is an empty tmpfs apart from the code (read-only) and the db dir.
      ProtectHome = "tmpfs";
      BindReadOnlyPaths = [ dir ];
      BindPaths = [ dataDir ];
    } // import ../hardening.nix;
  };
}
