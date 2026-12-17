#!/usr/bin/env python3
"""PreToolUse guard for sops secrets on tin.

Policy (see ~/.claude/CLAUDE.md, "Secrets"): agents never call sops directly
or read key material; they inject a secret into one command with
`with-secret NAME -- cmd`, which needs the user's approval unless it matches
a standing permission below.

Bash: deny direct sops calls, age keys, /run/secrets, /proc/*/environ, and
with-secret into an env-dumping command. Other with-secret uses -> ask.
Read: deny age keys, /run/secrets, /proc/*/environ.

Gemini (T3's Antigravity provider, agy CLI): run with --gemini from
<gemini-dir>/config/hooks.json. Same denies, no "ask"; agy's PreToolUse format:
stdin {"toolCall": {"name", "args"}}, stdout {"decision", "reason"}.
run_command is checked like Bash; every other tool has its string args checked
like Read paths.

This is a tripwire, not a sandbox: a script written to disk and then run
won't be inspected.
"""
import json
import re
import sys

# with-secret uses that need no prompt: (key, command regex after "--").
STANDING = []

# A temporary pass for these keys, without a prompt, until AUTO_UNTIL. It has
# lapsed. Key names as in agentKeys, modules/with-secret. Env-dumping denies
# still applied.
import datetime
AUTO_UNTIL = datetime.datetime(2026, 11, 28, 12, 0, tzinfo=datetime.timezone.utc)
AUTO_KEYS = {
    "ANTHROPIC_API_KEY", "OPENAI_API_KEY", "GEMINI_API_KEY", "ZAI_API_KEY",
    "ZAI_CODING_PLAN_KEY", "TINKER_API_KEY", "openrouter_api_key",
    "huggingface_token", "r2_access_key_id", "r2_secret_access_key",
    "urlquery_api_key", "urlscan_api_key", "FAL_KEY", "youtube_cookies",
    "vastai_api_key", "colab_oauth_token",
}

SOPS_CALL = re.compile(r"(?<![\w.-])sops(?![\w.-])")
# with-secret-root prints a value to stdout; only the with-secret wrapper calls it.
KEY_PATHS = re.compile(r"\.config/sops|/run/secrets|/proc/[^/\s]*/environ|age/keys\.txt|with-secret-root|ssh_host_ed25519_key(?!\.pub)")
WITH_SECRET = re.compile(r"(?<![\w.-])with-secret\s+(\S+)\s+--\s+([^;&|\n]*)")
DUMPERS = re.compile(r"(env|printenv|echo|printf|set|declare|export|cat|tee|sh|bash|fish|zsh)\b|(python3?|node|perl|ruby)\s+-[ce]\b")


GEMINI = "--gemini" in sys.argv[1:]


def decide(decision, reason):
    if GEMINI:
        # There is no prompt to show here, so "ask" becomes no objection (the
        # owner's choice, 2026-11-18). Hard denies still apply.
        if decision == "ask":
            sys.exit(0)
        print(json.dumps({"decision": decision, "reason": reason}))
        sys.exit(0)
    print(json.dumps({"hookSpecificOutput": {
        "hookEventName": "PreToolUse",
        "permissionDecision": decision,
        "permissionDecisionReason": reason,
    }}))
    sys.exit(0)


def check_bash(cmd):
    if KEY_PATHS.search(cmd):
        decide("deny", "secret-guard: secret key material and process environments are off-limits.")
    uses = WITH_SECRET.findall(cmd)
    # Strip with-secret invocations so their "--" commands don't trip the sops check.
    if SOPS_CALL.search(WITH_SECRET.sub("", cmd)):
        decide("deny", "secret-guard: don't call sops directly. To use a secret, ask the user, "
                       "then run `with-secret NAME -- command`. Key names: read secrets.yaml's "
                       "top-level keys (values are encrypted). To search text mentioning sops, use Grep/Read.")
    if not uses:
        return
    def standing(name, rest):
        return any(name == k and re.match(pat, rest.lstrip()) for k, pat in STANDING)
    if all(standing(n, r) for n, r in uses):
        return
    for name, rest in uses:
        if DUMPERS.match(rest.lstrip()):
            decide("deny", f"secret-guard: with-secret {name} into a shell/env/print command could expose the value.")
    if datetime.datetime.now(datetime.timezone.utc) < AUTO_UNTIL and all(n in AUTO_KEYS for n, _ in uses):
        return
    names = ", ".join(sorted({n for n, _ in uses}))
    decide("ask", f"secret-guard: this command injects {names}. Approve only if you agreed to this use.")


def check_read(path):
    if KEY_PATHS.search(path or ""):
        decide("deny", "secret-guard: secret key material and process environments are off-limits.")


def strings(value):
    if isinstance(value, str):
        yield value
    elif isinstance(value, dict):
        for v in value.values():
            yield from strings(v)
    elif isinstance(value, list):
        for v in value:
            yield from strings(v)


def main_gemini(data):
    call = data.get("toolCall") or {}
    name, args = call.get("name"), call.get("args") or {}
    if name == "run_command":
        check_bash(args.get("CommandLine") or args.get("commandLine") or args.get("command") or "")
    else:
        for value in strings(args):
            check_read(value)


def main():
    try:
        data = json.load(sys.stdin)
    except ValueError:
        return
    if GEMINI:
        main_gemini(data)
        return
    tool, inp = data.get("tool_name"), data.get("tool_input") or {}
    if tool == "Bash":
        check_bash(inp.get("command", ""))
    elif tool == "Read":
        check_read(inp.get("file_path", ""))


if __name__ == "__main__":
    main()
