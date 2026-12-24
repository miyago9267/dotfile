---
name: grok-human-voice-adapter
status: installed-unverified
runtime-scope: grok-compatible
---

# Grok Human-Voice Adapter Contract

Grok CLI `0.2.106` is installed locally from the inspected xAI installer at
`https://x.ai/cli/install.sh`. The installer wrote `~/.grok/` and linked `grok`
and `agent` into `~/.local/bin`; it was run with `SHELL=/bin/none`, so it did
not modify `~/.zshrc`.

## Runtime layers

Grok has two explicit launchers:

- `grok-native` -- strict native mode. It uses a private process `HOME`, keeps
  Grok state/auth in `GROK_HOME`, and disables Claude compatibility cells.
- `grok-compat` -- opt-in compatibility mode. It uses the normal `HOME` and
  explicitly enables Claude compatibility cells.

Run `bash script/common/setup_grok.sh` after pulling the dotfiles. It links the
generated native entry to `$GROK_HOME/AGENTS.md` and installs both launchers in
`~/.local/bin`. The bare `grok` command is intentionally left untouched.

Shoal orchestration is deliberately separate. Its source of truth is the
grok output of `shoal` (`hosts/grok/dist`, local repo at
`~/Project/Active/shoal`). Install or update it with
`python3 tools/install_grok.py` from the shoal repo (dry-run by default; add
`--apply` to write, `--restore <backup-dir> --apply` to roll back). It installs
agents, roles, the orchestration rules and two native hooks from shoal's
committed HEAD, and backs up every replaced file plus `config.toml` first.
`setup_grok.sh` does not merge shoal roles or policy into the root
`AGENTS.md`. `plugins/pilotfish-grok/` is kept only as the historical upstream
v1.0.6 reference.

The Grok persona comes from `config/ai/personas/grok.md`. The setup script
injects it when it builds the entry under `config/ai/generated/grok/`, and
`config/ai/runtime-bindings.yaml` records the binding. The native entry is
required because Grok does not execute Claude's SessionStart hooks, and the
Claude-compatible `~/.claude/Claude.md` is not a source of the Grok persona.

## Claude compatibility boundary

Claude compatibility is not the shared persona source. Keep it disabled for
normal Grok work and enable it only through `grok-compat` when a session
actually needs Claude content.

`compat.claude.agents = false` does not currently gate `.claude/agents`
subagent discovery. Native mode handles this product gap by isolating the
process `HOME`; it does not move or modify Claude's own agent directory.

Grok's compatibility discovery currently loads the existing Claude-compatible
surface. `grok inspect --json` confirmed:

- `human-voice` is enabled.
- Source: `~/.claude/skills/human-voice/SKILL.md`.
- Repository source: `config/ai/claude/skills/human-voice/SKILL.md`.
- The source remains managed by `script/common/setup_claude.sh`.
- The same inspection also reported broader Claude-compatible global rules,
  hooks, skills, and agents as loaded.

Grok's user config currently points `[skills].paths` at
`config/ai/codex/skills`, so those explicitly configured skills remain available
in native mode. This path is an approved shared-skill boundary; Claude-native
skills are not used as the persona source.

## Still unverified

- OAuth/device login has not been run; credentials remain user-owned.
- Free-trial eligibility and account limits require Miyago's own Grok account
  flow and are not assumed from the installer.
- Grok host lifecycle recap equivalence is not established. Until verified, the
  agent fallback recap remains required after meaningful work.
- Tool, working-directory, and project-trust behavior need a post-login smoke
  test before claiming full runtime parity.
- Native and compatibility discovery have been verified with `inspect`, but a
  real external prompt has not been sent as part of this setup.

## Activation boundary

The native adapter and launchers are safe to install before login because they
contain no credentials or machine-local state. Use `grok-native` for normal
work. Use `grok-compat` only when Claude compatibility is intentional. Do not
add credentials, provider routing, shell hooks, or machine-local state to this
repository.
