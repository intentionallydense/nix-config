# agent-hooks: the hook scripts that coding agents run here, read-only in
# /etc/agent-hooks, so that no agent changes them by accident.
#
# - secret-guard.py (PreToolUse): keeps secrets out of an agent's context.
# - ai-news.py (SessionStart): adds grokbot's AI-news digest.
#
# Who runs them is set by hand, outside this repo: ~/.claude/settings.json (Claude
# Code, and ligand, which reads the same file) and Gemini's hooks.json below
# ~/.t3/userdata/providers/antigravity/. If a script moves, change those first:
# a path that doesn't exist is a guard that doesn't run.
#
# Used by: tin.
{ ... }:
{
  environment.etc = {
    "agent-hooks/secret-guard.py".source = ./secret-guard.py;
    "agent-hooks/ai-news.py".source = ./ai-news.py;
  };
}
