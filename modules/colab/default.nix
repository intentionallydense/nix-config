# colab: Google's Colab CLI, wired to with-secret so agents can use Colab
# compute (Sylvia's Google AI Ultra compute units).
#
#   with-secret colab_oauth_token -- colab run --gpu T4 train.py --epochs 3
#   with-secret colab_oauth_token -- colab new -s job --gpu L4
#   with-secret colab_oauth_token -- colab exec -s job -f script.py
#   with-secret colab_oauth_token -- colab stop -s job
#   with-secret colab_oauth_token -- colab usage
#   colab skill          # the CLI's own agent guide (no token needed)
#
# Auth: the token is an OAuth refresh token ("authorized_user" JSON) kept in
# sops as colab_oauth_token. The wrapper writes it to a private file in
# $XDG_RUNTIME_DIR for the length of one command, runs the CLI with
# `--auth adc` against it, and deletes it on exit. Nothing goes into the OS
# keyring or ~/.config, so without with-secret the CLI can't sign in.
#
# Scopes are cut down to openid + userinfo.{email,profile} + colaboratory:
# the upstream CLI also asks for cloud-platform (every GCP project on the
# account) and drive.file, which we don't want agents holding. The token's
# worst case is spending the account's Colab compute units.
#
# The wrapper also refuses `drivemount` and `auth` (they hand the VM the
# account's Drive or GCP credentials), `update` (bump the version here
# instead) and the --auth/--client-oauth-config overrides.
#
# Minting the token (as sylvia, once, or again after revoking it):
#   colab-login        # sign in, paste the code; writes colab_oauth_token
# then commit secrets/secrets.yaml as iodide and rebuild.
#
# Runtime session tokens (short-lived, per VM) live in
# ~/.config/colab-cli/sessions.json, mode 0600, as the CLI keeps them.
#
# Used by: tin.
{ pkgs, username, ... }:
let
  py = pkgs.python3Packages;

  jupyter-mimetypes = py.buildPythonPackage rec {
    pname = "jupyter-mimetypes";
    version = "0.2.0";
    format = "wheel";
    src = pkgs.fetchurl {
      url = "https://files.pythonhosted.org/packages/py3/j/jupyter_mimetypes/jupyter_mimetypes-${version}-py3-none-any.whl";
      sha256 = "e6dcd989258e3fc944365b656d9173191517e0e393bd878e97ce500e5b388527";
    };
    dependencies = with py; [
      pyarrow
      typing-extensions
    ];
    pythonImportsCheck = [ "jupyter_mimetypes" ];
  };

  jupyter-kernel-client = py.buildPythonPackage rec {
    pname = "jupyter-kernel-client";
    version = "0.9.0";
    format = "wheel";
    src = pkgs.fetchurl {
      url = "https://files.pythonhosted.org/packages/py3/j/jupyter_kernel_client/jupyter_kernel_client-${version}-py3-none-any.whl";
      sha256 = "77acb8f2f738d97625d6bd01ee8cf21c4d59790b7ba464108712db3870416f20";
    };
    dependencies = with py; [
      jupyter-client
      jupyter-core
      jupyter-mimetypes
      requests
      traitlets
      typing-extensions
      websocket-client
    ];
    pythonImportsCheck = [ "jupyter_kernel_client" ];
  };

  colab-cli = py.buildPythonApplication rec {
    pname = "google-colab-cli";
    version = "0.8.0";
    format = "wheel";
    src = pkgs.fetchurl {
      url = "https://files.pythonhosted.org/packages/py3/g/google_colab_cli/google_colab_cli-${version}-py3-none-any.whl";
      sha256 = "5e623d0b34e6efa84ea81571d0cec60099e06aebe7ea345ec62f53e810da2ec1";
    };
    dependencies = with py; [
      click
      filelock
      google-auth
      google-auth-oauthlib
      html2text
      jupyter-kernel-client
      keyring
      nbformat
      packaging
      prompt-toolkit
      pydantic
      pygments
      requests
      rich
      typer
      typing-extensions
      websocket-client
    ];
    # nixpkgs' versions are newer than some pins; the CLI only needs the APIs.
    pythonRelaxDeps = true;
    # Narrow the OAuth scopes (see header). --replace-fail breaks the build if
    # upstream changes the list, so a bump can't silently widen them again.
    postInstall = ''
      substituteInPlace $out/${py.python.sitePackages}/colab_cli/auth.py \
        --replace-fail '    "https://www.googleapis.com/auth/cloud-platform",
      ' "" \
        --replace-fail '    "https://www.googleapis.com/auth/drive.file",
      ' ""
    '';
    pythonImportsCheck = [ "colab_cli" ];
  };

  colab = pkgs.writeShellApplication {
    name = "colab";
    text = ''
      cli=${colab-cli}/bin/colab

      # Find the subcommand, refusing global auth overrides on the way.
      sub=""
      args=("$@")
      for ((i = 0; i < ''${#args[@]}; i++)); do
        a=''${args[i]}
        case $a in
          --auth | --auth=* | -c | --client-oauth-config | --client-oauth-config=*)
            echo "colab (tin): $a is fixed by the wrapper; see modules/colab" >&2
            exit 64 ;;
          --config) i=$((i + 1)) ;;
          -*) ;;
          *) sub=$a; break ;;
        esac
      done
      case $sub in
        drivemount | auth)
          echo "colab (tin): '$sub' would give the VM the account's Drive/GCP access; not allowed here" >&2
          exit 64 ;;
        update)
          echo "colab (tin): the CLI is pinned in nix-config modules/colab; bump it there" >&2
          exit 64 ;;
      esac

      if [[ -z "''${colab_oauth_token:-}" ]]; then
        unset colab_oauth_token
        case $sub in
          "" | help | skill | SKILL | readme | README | version) exec "$cli" --auth adc "$@" ;;
        esac
        echo "colab (tin): run it as: with-secret colab_oauth_token -- colab $*" >&2
        exit 1
      fi

      umask 077
      cred=$(mktemp "''${XDG_RUNTIME_DIR:-/tmp}/colab-adc.XXXXXX")
      trap 'rm -f "$cred"' EXIT
      trap 'exit 130' INT
      trap 'exit 143' TERM HUP
      printf '%s' "$colab_oauth_token" > "$cred"
      unset colab_oauth_token
      rc=0
      GOOGLE_APPLICATION_CREDENTIALS=$cred "$cli" --auth adc "$@" || rc=$?
      exit "$rc"
    '';
  };

  # Sign in and print the refresh token as authorized_user JSON. Prompts go
  # to stderr so only the token reaches stdout (and secrets-set).
  mintToken = pkgs.writeText "colab-mint-token.py" ''
    import json, sys
    from importlib import resources
    from colab_cli import auth

    cfg = json.loads(resources.files("colab_cli").joinpath("oauth_config.json").read_text())
    out, sys.stdout = sys.stdout, sys.stderr
    try:
        creds = auth._run_remote_flow(cfg)
    finally:
        sys.stdout = out
    info = json.loads(creds.to_json())
    info = {k: info[k] for k in ("client_id", "client_secret", "refresh_token")}
    info["type"] = "authorized_user"
    sys.stdout.write(json.dumps(info))
  '';

  colab-login = pkgs.writeShellApplication {
    name = "colab-login";
    text = ''
      if [[ $(id -un) == ${username} ]]; then
        echo "colab-login: run this from the admin account (sylvia), not ${username}" >&2
        exit 1
      fi
      echo "Signing in for Colab (scopes: openid, email, profile, colaboratory)." >&2
      echo "Use the Google account that holds the AI Ultra compute units." >&2
      /run/wrappers/bin/sudo -v
      ${py.python.withPackages (_: [ (py.toPythonModule colab-cli) ])}/bin/python3 -I ${mintToken} \
        | secrets-set colab_oauth_token
      echo "Saved colab_oauth_token. Ask the iodide session to commit secrets.yaml, then rebuild." >&2
    '';
  };
in
{
  environment.systemPackages = [
    colab
    colab-login
  ];
}
