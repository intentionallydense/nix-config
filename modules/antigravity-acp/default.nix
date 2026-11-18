# antigravity-acp: Google's Antigravity ACP server, the runtime T3 Code's
# "Antigravity" provider drives (Gemini models, Google-account sign-in).
#
# T3 can download this itself into ~/.t3, but that copy lives outside Nix.
# Packaged here instead, with the same zip and sha256 T3 pins (T3 0.1.9 pins
# 1.4.5). On iodide's PATH, T3 finds `agy_acp_server.par` and checks for its
# `localharness_external` sibling, so both go in bin/.
#
# The .par is a ~930 MB self-extracting Python bundle (zip appended to an ELF)
# that only needs glibc. Only set the interpreter: strip/patchelf --shrink-rpath
# and friends would corrupt the appended archive, so the rest of fixup is off.
# localharness_external is static.
#
# nodejs rides along: T3 needs a `node` on PATH for Antigravity sign-in and
# sessions ("Antigravity sign-in requires Node.js" otherwise).
#
# Bumping: when T3 updates its pinned release, change version + hash (copy the
# sha256 hex from the T3 error/installer, or `nix store prefetch-file`).
#
# Used by: tin.
{ pkgs, username, ... }:
let
  agy-acp-server = pkgs.stdenvNoCC.mkDerivation rec {
    pname = "agy-acp-server";
    version = "1.4.5";
    src = pkgs.fetchurl {
      url = "https://dl.google.com/agy-extensions/releases/linux/agy-acp-server-${version}-linux-x86_64.zip";
      hash = "sha256-kjkjoNfcgHP2bMb3hkejEH46fuK34aJN+LOSe1GIATs=";
    };
    nativeBuildInputs = [
      pkgs.unzip
      pkgs.patchelf
    ];
    sourceRoot = ".";
    dontConfigure = true;
    dontBuild = true;
    dontFixup = true;
    installPhase = ''
      runHook preInstall
      install -Dm755 agy_acp_server.par $out/bin/agy_acp_server.par
      install -Dm755 localharness_external $out/bin/localharness_external
      patchelf --set-interpreter "$(cat ${pkgs.stdenv.cc}/nix-support/dynamic-linker)" \
        $out/bin/agy_acp_server.par
      runHook postInstall
    '';
    meta = {
      description = "Antigravity ACP server (runtime for T3 Code's Antigravity provider)";
      homepage = "https://antigravity.google";
      license = pkgs.lib.licenses.unfree;
      platforms = [ "x86_64-linux" ];
      sourceProvenance = [ pkgs.lib.sourceTypes.binaryNativeCode ];
    };
  };
in
{
  # T3 runs its Antigravity sign-in and session helpers under `node` from PATH
  # (any version; it only refuses its own bundled runtime).
  users.users.${username}.packages = [
    agy-acp-server
    pkgs.nodejs
  ];
}
