---
id: RUN-17
title: "<project>/env sets variables in the project and deploy containers"
area: runtime
applies-to:
  - "nixenv.sh"
enforced-by:
  - tests/unit/52-project-env.sh
---

# RUN-17: <project>/env sets variables in the project and deploy containers

## Rule

- The host-side file `<project>/env` holds `KEY=VALUE` lines in the CORE-09
  syntax: `#` comments, an optional `export `, blanks around `=`, one pair of
  matching quotes, CRLF tolerated. It MUST be parsed on the host
  (`project_env_exports`) and never sourced or evaluated there.
- `project_env_write` turns it into `<project>/.env.sh`: one
  `export KEY='value'` line per valid entry, single-quoted by nixenv so nothing
  in a value is expanded. It is always written (header only when there is
  nothing to set), rewritten IN PLACE (keeps the bind-mounted inode), and both
  files are mode 600. `env` is scaffolded comments-only by `init`, `import` and
  `start` and never clobbered. A symlinked `env` or `.env.sh` is refused.
- Refused with a warning that names the line and key, never the value:
  a name not matching `[A-Za-z][A-Za-z0-9_]*` (≤128), a name in
  `PROJECT_ENV_RESERVED` or starting with a `PROJECT_ENV_RESERVED_PREFIXES`
  prefix (`NIXENV_`, `GIT_CONFIG_`, `SSH_`). The reserved list covers what
  nixenv sets (PATH, HOME, the proxy and CA variables, `ZMX_DIR`,
  `CLAUDE_CODE_PROJECT_DIR_NAME`, `HISTFILE`…) AND every UPPERCASE variable
  the entrypoints assign outside heredocs.
- `cmd_run` (also for an already-running container) and `deploy_open`
  regenerate it and mount it read-only at `/etc/nixenv/env.sh`.
- Both entrypoints append, as the LAST line of `.zshenv`, a guarded
  `. /etc/nixenv/env.sh`, so its values win over nixenv's defaults (`EDITOR`,
  `LANG`) and every login reads the current file. The project entrypoint also
  sources it at the start of the background block (hooks and services inherit
  it), after an `sh -n` check, and never in the main script (sshd setup).
- `container_needs_recreate` warns when the file sets something and the
  running container has no `/etc/nixenv/env.sh` mount.
- Export: `env` is in `EXPORT_SECRET_PATHS` (only with `--with-home`),
  `.env.sh` in `EXPORT_SKIP_PATHS`. Import gates `env` (EXP-04) and keeps it
  mode 600.

## Why

Users wanted one set of variables (API URLs, tokens) in both the dev and the
deploy container. `extra-parameters` never reaches the deploy container, and
even in the dev one a `-e` never reaches an ssh login: sshd builds a fresh
environment. The deploy container holds the forwarded agent, so the file must be
one the dev container cannot write (DEP-01): a host-side file, mounted
read-only. Values such as `LD_PRELOAD`, `BASH_ENV` or `GIT_SSH_COMMAND` run code,
hence the import gate. Hooks and services run in the entrypoint's own shell, so
a variable named like one of its internals (`APP_MOUNT`, `SVROOT`, `RUNSV`)
would change what the entrypoint does; the unit test fails when a new one is
not reserved. A syntax error in a sourced file ends a dash script, which here
would mean no services.

## How

`start` applies an edit to NEW shells at once (`.zshenv` re-reads the mounted
file); hooks and services see it after `stop && start`; `deploy` reads it at
each session. `project_env_count` feeds the recreate check.
