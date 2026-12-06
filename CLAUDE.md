@AGENTS.md

# Claude Code

The Codex parts of `AGENTS.md` do not apply here; the Claude Code harness is `.claude/`:

- Topic instructions load by themselves from `.claude/rules/` (path-scoped copies of `.codex/instructions/`): no need to read `.codex/instructions/` first. Edit both copies when a convention changes.
- Skills are `.claude/skills/` (`.agents/skills/` is Codex's copy; `code-review` is the built-in skill).
- Hooks (`.claude/settings.json`): `guard-git.sh` asks before protected git commands and denies `+refspec` and `--mirror` pushes; force pushes are denied by permission rules; `track-new-file.sh` and `format-nix.sh` replace the Codex patch hook; `lint-on-stop.sh` runs `scripts/lint.sh`.
- Merging into `main` has no Auto-review: `merge-branch` runs `git merge` with the reviewed commit hash, and the guard hook shows the owner the command to confirm. `.codex/hooks/merge-main.sh` and `.codex/rules/` are not used.
- The `nixos` MCP server is `mcp__nixos`.
