# Releasing nixenv

Pushing a `vX.Y.Z` tag is the whole release. `.github/workflows/release.yml`
verifies it, publishes a GitHub release, and updates the Homebrew tap.
`./release.sh` drives all of it from your machine, version bump included:

```sh
./release.sh 0.4.0          # the version is mandatory
```

`release.sh` only runs on `main`. It checks the tree has no uncommitted changes
and isn't behind `origin/main`, then sets `NIXENV_VERSION` in `nixenv.sh` and
the `rev` in `docs/index.html`, runs the syntax check and unit tests (reverting
the bump if they fail), asks once, commits **only those two files** as
`release X.Y.Z`, tags that commit, and pushes `main` and the tag together
(`--atomic`). It then follows the **release** workflow through GitHub's REST
API (naming the failed step and linking the run if it breaks), and publishes
the formula — to this repo and to the tap, which it clones into
`./homebrew-nixenv/` (git-ignored). If the workflow's own formula job already
did that (`TAP_TOKEN` set), those steps are no-ops.

It's safe to re-run: it resumes where it stopped, and does nothing once the
release is complete. If a release failed and you've pushed a fix, move the tag
with `./release.sh X.Y.Z --retag` (it also deletes the failed GitHub release, after
confirming). `--yes` skips the prompt. It needs only `git` and `curl` — no
GitHub CLI. For the API it uses, first found: `$GITHUB_TOKEN`, else **the token
git pushes with** (`git credential fill` for github.com: a credential store, the
macOS Keychain, Git Credential Manager; only a token-shaped password, never an
account password, and never a prompt), else `~/.nixenv/github_token`. Without
any, reads are anonymous (60 API requests/hour per IP, enough for a release).
`--retag` needs a token with Contents: write to delete a failed GitHub release —
without it, delete the release on its page and re-run. A rejected token (401) or
a rate limit stops it at once with the cause and the token's source; it never
turns into "no run showed up". The push
shows git's own output: if it seems to stop there, git is waiting for
credentials or a signing passphrase.

Doing it by hand instead:

```sh
./tests/run.sh
git tag -a v0.2.0 -m "nixenv 0.2.0"
git push && git push --tags
```

Then watch **Actions → release**; the rest is automatic when `TAP_TOKEN` is
set (otherwise see "Manual fallback" below).

---

## The very first release (bootstrap)

Do this once, in this order. **Tag before creating the tap**: the formula in this
repo ships a placeholder `sha256`, and the real one can only be computed from the
tarball GitHub builds for the tag. A tap published with the placeholder gives
users `SHA256 mismatch` on every install.

```sh
# 1. tag — release.yml verifies + publishes; the tap job skips (no TAP_TOKEN yet)
./tests/run.sh
git tag -a v0.1.0 -m "nixenv 0.1.0" && git push && git push --tags

# 2. now the tarball exists, so the formula can be made correct
./packaging/homebrew/update-formula.sh 0.1.0

# 3. create the tap — the 'homebrew-' prefix is how brew resolves rande/nixenv
gh repo create rande/homebrew-nixenv --public \
  --description "Homebrew tap for nixenv"
git clone https://github.com/rande/homebrew-nixenv ../homebrew-nixenv
mkdir -p ../homebrew-nixenv/Formula
cp packaging/homebrew/Formula/nixenv.rb ../homebrew-nixenv/Formula/
(cd ../homebrew-nixenv && git add -A \
   && git commit -m "nixenv 0.1.0" && git push)

# 4. commit the real sha back here too, so the repo and the tap agree
git commit -am "homebrew: nixenv 0.1.0" && git push

# 5. verify end to end
brew install rande/nixenv/nixenv && nixenv --version
```

`brew install` fails with `Repository not found` until step 3 — that's this
missing repo, not a broken formula.

**Then add a `TAP_TOKEN` secret** on *this* repo (Settings → Secrets and
variables → Actions): a fine-grained PAT with **Contents: write** on
`rande/homebrew-nixenv`. The default `GITHUB_TOKEN` cannot push to another
repository, which is the whole reason this secret exists. With it set, steps 2–4
happen automatically on every future tag.

Without it, releases still succeed — the tap job skips with a `::notice::` and you
repeat steps 2–4 by hand (see [Manual fallback](#manual-fallback)).

## What the tag triggers

Three jobs, each gated on the one before it, so nothing is published if the
checks fail:

```
verify ──► release ──► formula
```

| Job | Does | Fails when |
|---|---|---|
| **verify** | tag vs `NIXENV_VERSION`, `bash -n`, unit suite, `nixenv --version` smoke test | the tag disagrees with the script, or any test fails |
| **release** | `gh release create --generate-notes`, attaching `nixenv.sh` + `LICENSE` | the tag already has a release |
| **formula** | `update-formula.sh`, commit to `main`, push to the tap | `TAP_TOKEN` missing → *skips*, doesn't fail |

### Why verify's first check matters most

The Homebrew formula's version comes from the tag, and its `test` block asserts
`nixenv --version` equals it. A tag that disagrees with `NIXENV_VERSION` would
therefore ship a formula that fails on **every user's machine and never on
yours**. That check is the only thing standing between a typo and that outcome.

### Why the formula can only be updated after the tag

The formula's `sha256` is of the source tarball **GitHub generates for the tag**,
which does not exist until the tag is pushed. So:

- the formula cannot be correct at tag time;
- the tagged commit still carries the *previous* `sha256`;
- the **tap**, not the tag, is what `brew` actually reads.

That's normal for Homebrew, but it surprises people who expect the tag to be
self-contained.

## Verifying a release

```sh
gh release view v0.2.0                          # notes + assets
curl -fsSL https://github.com/rande/nixenv/releases/latest/download/nixenv.sh \
  | head -3                                     # the single-file install path
brew update && brew upgrade nixenv && nixenv --version
```

Before publishing, you can also exercise the formula locally:

```sh
brew install --build-from-source packaging/homebrew/Formula/nixenv.rb
brew test nixenv          # works without Docker: --version/--help need no engine
brew audit --strict --formula packaging/homebrew/Formula/nixenv.rb
brew uninstall nixenv
```

## When something goes wrong

**`verify` failed.** Nothing was published. Fix, then re-tag — a tag can't be
moved once pushed without deleting it:

```sh
git tag -d v0.2.0
git push origin :refs/tags/v0.2.0
# ...fix, commit...
git tag -a v0.2.0 -m "nixenv 0.2.0" && git push --tags
```

**Tag and `NIXENV_VERSION` disagree.** The error names both values. Bump the
script, commit, then delete and re-push the tag as above.

**The formula job skipped.** `TAP_TOKEN` is unset. Finish by hand below.

**The formula is wrong / the sha doesn't match.** Re-run the helper against the
existing tag; it is idempotent and re-verifies the version inside the tarball:

```sh
./packaging/homebrew/update-formula.sh 0.2.0            # rewrite url + sha256
./packaging/homebrew/update-formula.sh 0.2.0 --check    # verify only, no writes
```

**`brew` still installs the old version.** `brew update` first — the tap is a git
repo and needs fetching.

## Manual fallback

No Actions involved:

```sh
# after the tag is pushed and the release exists
./packaging/homebrew/update-formula.sh 0.2.0
cp packaging/homebrew/Formula/nixenv.rb ../homebrew-nixenv/Formula/
(cd ../homebrew-nixenv && git commit -am "nixenv 0.2.0" && git push)
```

`update-formula.sh` refuses if the script's version, the requested version, or
the version inside the downloaded tarball disagree — the same guards the workflow
relies on, because it calls this exact script.

## Version numbering

`NIXENV_VERSION` at the top of `nixenv.sh` is the source of truth; the tag
mirrors it with a `v` prefix. Only `v[0-9]+.[0-9]+.[0-9]+` triggers the workflow,
so `v0.2` or `v0.2.0-rc1` will push a tag that does nothing.

Rough guidance, given users pin nothing and `brew upgrade` is the norm:

- **patch** — fixes that need no action from anyone.
- **minor** — new commands, new templates, new config files.
- **major** — anything that invalidates existing projects: a change to the
  per-project layout under `~/.nixenv/projects/`, volume naming, or the base
  flake dropping something projects relied on.

Bumping the pinned nixpkgs in the base flake deserves at least a minor, since it
rebuilds every user's shared store.

## Bumping a pinned binary (zmx)

The base flake installs zmx as a prebuilt tarball pinned by sha256, so
the base build stays pure and a replaced upstream file fails the build. To
upgrade, change `zmxVersion` **and** both entries of `zmxHashes` in the
`NIXENV_FLAKE` heredoc of `nixenv.sh`:

```sh
v=0.8.1
for a in x86_64 aarch64; do
  curl -fsSL "https://zmx.sh/a/zmx-$v-linux-$a.tar.gz.sha256"   # upstream's published hash
  curl -fsSL "https://github.com/neurosnap/zmx/releases/download/v$v/zmx-$v-linux-$a.tar.gz" \
    | shasum -a 256                                             # what you actually download
done
```

The two must agree (they're also shown as `sha256:` digests on the GitHub
release page). Then update the hashes in `tests/unit/26-pinned-fetches.sh`,
run `./nixenv.sh build`, and release as a **minor** — every user's store
rebuilds the zmx path.

## Refreshing the base flake.lock

nixenv ships the base flake's `flake.lock` inside `nixenv.sh` (TOOL-09), so
every machine on a version builds the same toolchain. Refresh it before a
release (`release.sh` warns while none is embedded):

```sh
./nixenv.sh update               # resolves the inputs, rebuilds, writes ~/.nixenv/context/flake.lock
./dev/embed-flake-lock.sh        # copies that lock into nixenv.sh (checks it first)
./tests/run.sh && git commit -am "chore(toolchain): refresh the base flake.lock"
```

The embedded lock only seeds a machine that has none yet; `update` keeps
rolling an existing one forward.
