# uv-cooldown: uv ignores package files uploaded in the last 7 days.
#
# Most malicious PyPI releases are found and pulled within days, so a short
# delay keeps agents' `uv add` / `uv lock` from installing a fresh compromise.
# System-wide config: uv reads $XDG_CONFIG_DIRS/uv/uv.toml (/etc/xdg on NixOS),
# or /etc/uv/uv.toml when that variable is unset (e.g. in some systemd units).
#
# Side effects:
#   - Each existing project re-locks once: uv.lock gains an [options]
#     exclude-newer-span header (resolved versions unchanged).
#   - Repos shared with people who don't use this setting would churn uv.lock
#     back and forth; there, run uv with UV_NO_CONFIG=1 (or --no-config) or
#     --frozen.
#   - Need a release from the last week (urgent fix)? Override per package:
#     `uv lock --exclude-newer-package 'pkg=2099-01-01'`, or UV_NO_CONFIG=1.
#
# Used by: tin.
{ ... }:
let
  uvToml = ''
    exclude-newer = "7 days"
  '';
in
{
  environment.etc."xdg/uv/uv.toml".text = uvToml;
  environment.etc."uv/uv.toml".text = uvToml;
}
