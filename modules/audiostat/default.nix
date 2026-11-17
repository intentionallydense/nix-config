# audiostat: measurements on audio as text, for agents that can't listen
# (code in ~/projects/audiostat; `audiostat guide` is the manual).
#
#   audiostat levels clip.mp4 --range 2.4:4.0
#   audiostat timeline clip.wav          # pitch, clicks, gaps, level steps
#   audiostat python script.py           # numpy, scipy, Pillow, audiostat importable
#
# Like `board`, the wrapper runs the project directory as it is, so a change
# there is live without a rebuild; only the Python libraries and ffmpeg come
# from here. It is deterministic and local: no models, no network, no secrets.
#
# -P keeps the current directory off sys.path, so running it inside a
# downloaded folder can't pick up a planted numpy.py or audiostat/. PYTHONPATH
# is set outright, not appended to, for the same reason.
#
# After a nixpkgs bump, re-lock ~/projects/audiostat to the same revision and
# run its tests (README there): they check the numbers against these library
# versions.
#
# Used by: tin.
{ pkgs, username, ... }:
let
  dir = "/home/${username}/projects/audiostat";
  python = pkgs.python3.withPackages (ps: [
    ps.numpy
    ps.scipy
    ps.pillow
  ]);
  audiostat = pkgs.writeShellApplication {
    name = "audiostat";
    runtimeInputs = [ pkgs.ffmpeg ];
    text = ''
      export PYTHONPATH="${dir}/src"
      exec ${python}/bin/python3 -P -m audiostat "$@"
    '';
  };
in
{
  environment.systemPackages = [ audiostat ];
}
