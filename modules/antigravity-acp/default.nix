# antigravity-acp: what T3 Code's "Antigravity" provider (Gemini models,
# Google-account sign-in) needs from the system.
#
# The ACP server itself (agy_acp_server.par + localharness_external) is no
# longer packaged here. T3 installs and updates it, the way it handles Claude
# Code: it downloads the release it pins into
# ~/.t3/tools/antigravity-acp/linux-x64/ and checks it against the sha256 baked
# into T3, so the runtime follows T3's pin instead of lagging behind a manual
# bump here. (Packaged 2026-11-01 -> 11-18; it fell behind T3's pin, 1.4.1 vs
# 1.4.5, without anyone noticing.)
#
# What still has to come from the system:
# - nix-ld (modules/nix-ld): the .par is an unpatched glibc ELF.
# - `node` on PATH: T3 runs its Antigravity sign-in and session helpers under
#   it ("Antigravity sign-in requires Node.js" otherwise; any version, it only
#   refuses its own bundled runtime).
#
# Gemini's home (sign-in, history, skills, hooks) is
# ~/.t3/userdata/providers/antigravity/<sha256 of the instance id>; it doesn't
# depend on where the runtime is installed.
#
# Used by: tin.
{ pkgs, username, ... }:
{
  users.users.${username}.packages = [ pkgs.nodejs ];
}
