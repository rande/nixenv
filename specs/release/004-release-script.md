---
id: REL-04
title: "release.sh drives a release end to end, offline-testable"
area: release
applies-to:
  - "release.sh"
  - "docs/index.html"
enforced-by:
  - tests/unit/34-release-script.sh
---

# REL-04: release.sh drives a release end to end, offline-testable

## Rule

- `release.sh <X.Y.Z>` (version mandatory): preflight (`main` only, no tracked
  changes, not behind origin) → bump `NIXENV_VERSION` + `<b id="rev">` in
  `docs/index.html` → syntax + unit suite (EXIT trap reverts the bump on
  failure) → pathspec commit of those two files → annotated tag →
  `git push --atomic origin main <tag>` WITHOUT `--quiet` → poll `release.yml`
  via the GitHub REST API with `curl` → pull → `update-formula.sh` → commit/push
  the formula here and to `./homebrew-nixenv/`.
- NO `gh` dependency, no `shasum`/`sha256sum` in it. Tokens go via
  `curl --config -`, never argv; a token is required only for `--retag`.
- API token, first found: `$GITHUB_TOKEN`, git's credential for github.com
  (`git credential fill` with `GIT_TERMINAL_PROMPT=0`, askpass off and
  `credential.interactive=false`; used only when it has a GitHub token prefix),
  then `~/.nixenv/github_token`.
- `api` MUST report every answer but a 404 on stderr, and a 401 or a rate limit
  (403 "rate limit", 429) MUST stop the release at the first call, naming the
  token's source. A failed lookup must never read as "no run yet".
- Idempotent: a tag is THIS release when it's HEAD or an ancestor differing only
  by the formula file; anything else needs `--retag`.

## Why

A hidden credential prompt under `--quiet` looked like a hang. Logs need auth,
so on failure it names the failed step and links the run instead.
Its lookups discarded the API's errors: with an expired `~/.nixenv/github_token`
every call got a 401, and after two minutes the 0.7.0 release reported "no
'release.yml' run showed up" for a run that was green. That token is nixenv's
read-only one; the one you push with is the right default for a release.

## How

`./homebrew-nixenv/` is git-ignored (checked with a trailing slash: a dir-only
pattern doesn't match a not-yet-existing path). The test runs the flow offline
with bare repos and a fake `curl`. It clears every git credential helper
(`GIT_CONFIG_NOSYSTEM`, an empty `credential.helper`), so a developer's Keychain
never reaches it.
