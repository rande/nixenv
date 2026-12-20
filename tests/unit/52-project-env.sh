#!/usr/bin/env bash
# <project>/env → variables in the project AND deploy containers (RUN-17).
source "$(dirname "$0")/../lib.sh"
source_nixenv

rm -rf "$PROJECTS_DIR"
mkdir -p "$PROJECTS_DIR/p"
P="$PROJECTS_DIR/p"
resolve_engine() { return 1; }   # never touch a real engine

# --- names ----------------------------------------------------------------------
for n in A api_url Api2 X_Y_Z; do
  valid_env_name "$n" || fail "name '$n' should be valid"
done
for n in "" _x 1A A-B "A B" 'A$' 'a;b'; do
  if valid_env_name "$n"; then fail "name '$n' should be refused"; fi
done
for n in PATH HOME HTTP_PROXY NIXENV_PROJECT GIT_CONFIG_COUNT SSH_AUTH_SOCK APP_MOUNT HOOK_STATUS; do
  env_name_reserved "$n" || fail "'$n' should be reserved"
done
for n in API_URL LANG EDITOR LD_PRELOAD; do
  if env_name_reserved "$n"; then fail "'$n' should not be reserved"; fi
done

# --- scaffold: comments only, mode 600, never clobbers ---------------------------------
project_env_write p
assert_file "$P/env" "scaffolded"
assert_file "$P/.env.sh" "generated even with nothing to set (the mount must exist)"
assert_eq "$(sed 's/#.*//' "$P/env" | tr -d '[:space:]')" "" "scaffold is comments only"
assert_eq "$(project_env_count p)" "0" "scaffold sets nothing"
for f in env .env.sh; do
  m="$(stat -c %a "$P/$f" 2>/dev/null || stat -f %Lp "$P/$f")"
  assert_eq "$m" "600" "$f is mode 600"
done
echo 'KEEP=1' > "$P/env"
write_env_scaffold p
assert_eq "$(cat "$P/env")" "KEEP=1" "scaffold never overwrites"

# --- parsing: comments, export, blanks, quotes, CRLF; bad lines warned ---------------
cat > "$P/env" <<'EOF'
# comment
API_URL=https://api.example.com
  export TOKEN = "s3cr3t with spaces"
SINGLE="it's"
QUOTED='a "b" $HOME `id` $(id)'
CRLF=yes
not a pair
1BAD=x
PATH=/evil
NIXENV_PROJECT=other
EMPTY=
EOF
printf 'CRLF2=ok\r\n' >> "$P/env"
warns="$(project_env_write p 2>&1 >/dev/null; project_env_write p 2>&1)"
assert_contains "$warns" "not KEY=VALUE" "malformed line warned"
assert_contains "$warns" "'1BAD' is not a variable name" "bad name warned"
assert_contains "$warns" "PATH is set by nixenv" "reserved name warned"
assert_not_contains "$warns" "/evil" "warnings never print a value"
gen="$(cat "$P/.env.sh")"
assert_not_contains "$gen" "PATH=" "reserved name dropped"
assert_not_contains "$gen" "NIXENV_PROJECT" "reserved prefix dropped"
assert_not_contains "$gen" "1BAD" "bad name dropped"

# Source the generated file in a clean sh and read the values back.
got="$(env -i sh -c '. "$1"; printf "%s|" "$API_URL" "$TOKEN" "$SINGLE" "$QUOTED" "$CRLF2" "${EMPTY-unset}"' sh "$P/.env.sh")"
assert_eq "$got" 'https://api.example.com|s3cr3t with spaces|it'"'"'s|a "b" $HOME `id` $(id)|ok||' "values round-trip verbatim, nothing expanded"
sh -n "$P/.env.sh" || fail "generated file is valid sh"
assert_eq "$(project_env_count p)" "7" "seven variables set"

# Rewritten in place: the container has the file bind-mounted.
ino() { ls -i "$1" | awk '{print $1}'; }
before="$(ino "$P/.env.sh")"
echo 'ONE=1' > "$P/env"
project_env_write p
assert_eq "$(ino "$P/.env.sh")" "$before" ".env.sh keeps its inode"
assert_eq "$(project_env_count p)" "1" "regenerated from the new env"

# Symlinks are refused (they would make us read or overwrite another file).
ln -sf /etc/hostname "$P/.env.sh.target" 2>/dev/null || true
rm -f "$P/.env.sh"; ln -s "$P/.env.sh.target" "$P/.env.sh"
if ( project_env_write p ) >/dev/null 2>&1; then fail "symlinked .env.sh refused"; fi
rm -f "$P/.env.sh" "$P/.env.sh.target"
mv "$P/env" "$P/env.real"; ln -s "$P/env.real" "$P/env"
if ( project_env_write p ) >/dev/null 2>&1; then fail "symlinked env refused"; fi
rm -f "$P/env"; mv "$P/env.real" "$P/env"

# --- wiring: both containers mount it, both entrypoints source it ------------------
for fn in cmd_run deploy_open; do
  src="$(declare -f "$fn" | code_only)"
  assert_contains "$src" 'project_env_write "$name"' "$fn regenerates .env.sh"
  assert_contains "$src" '"$pdir/.env.sh":/etc/nixenv/env.sh:ro' "$fn mounts it read-only"
done
rm -rf "$CONTEXT_DIR"; materialize_context
ep="$(code_only < "$CONTEXT_DIR/entrypoint.sh")"
dep="$(code_only < "$CONTEXT_DIR/deploy-entrypoint.sh")"
line="echo 'if [ -r /etc/nixenv/env.sh ]; then . /etc/nixenv/env.sh; fi' >> \"\$HOME_DIR/.zshenv\""
assert_contains "$ep" "$line" "dev .zshenv sources it"
assert_contains "$dep" "$line" "deploy .zshenv sources it"
# Last write to .zshenv in each, so its values win over nixenv's defaults.
for f in entrypoint.sh deploy-entrypoint.sh; do
  last="$(code_only < "$CONTEXT_DIR/$f" | grep -n '\.zshenv"' | tail -n 1)"
  assert_contains "$last" "/etc/nixenv/env.sh" "$f: env is the last thing added to .zshenv"
done
# Hooks/services: sourced inside the background block, not the main script.
bg="$(awk '/^\($/{on=1} on{print} /^\) &$/{on=0}' "$CONTEXT_DIR/entrypoint.sh" | code_only)"
assert_contains "$bg" '. /etc/nixenv/env.sh' "hooks and services get it"
sh -n "$CONTEXT_DIR/entrypoint.sh" || fail "entrypoint parses"
sh -n "$CONTEXT_DIR/deploy-entrypoint.sh" || fail "deploy entrypoint parses"

# Every UPPERCASE variable the entrypoints assign is reserved: hooks and
# services run in the entrypoint's shell, so the file must not change them.
# Heredoc bodies are skipped: that is generated content (.zshenv defaults such
# as EDITOR/LANG, which the file may override), not the entrypoint's own code.
no_heredocs() {
  awk 'term != "" { if ($0 == term) term = ""; next }
       match($0, /<<[\047"]?[A-Z]+/) { t = substr($0, RSTART + 2, RLENGTH - 2); gsub(/[\047"]/, "", t); term = t }
       { print }'
}
for f in entrypoint.sh deploy-entrypoint.sh; do
  for v in $(no_heredocs < "$CONTEXT_DIR/$f" | code_only | grep -oE '(^|[;[:space:]])[A-Z][A-Z0-9_]*=' | tr -d ' ;=' | sort -u); do
    env_name_reserved "$v" || fail "$f assigns $v, which <project>/env could override — add it to PROJECT_ENV_RESERVED"
  done
done

# --- export / import ------------------------------------------------------------
path_in_list env "$EXPORT_SECRET_PATHS" || fail "env travels only with --with-home"
path_in_list .env.sh "$EXPORT_SKIP_PATHS" || fail ".env.sh is regenerated, never exported"
out="$(export_project_files "$P" 0)"
assert_not_contains "$out" "env" "no env file without --with-home"
out="$(export_project_files "$P" 1)"
assert_contains "$out" "env" "env with --with-home"
assert_not_contains "$out" ".env.sh" ".env.sh never"
assert_contains "$(declare -f import_meta_files)" 'env)' "import gates env"

# Copies of a secret are secret too: a declined import's env.imported, editor
# backups and swap files. A default export carried them all.
X="$NIXTEST_HOME/leaky"; rm -rf "$X"; mkdir -p "$X/home/.ssh"
for f in env env.imported env~ env.bak .env.swp .env.sh deploy_ssh_config.imported \
         home/.git-credentials home/.git-credentials~ home/.gitconfig.credentials.orig \
         home/.ssh/id_ed25519 allowed_hosts home/.gitconfig.identity; do
  echo "TOKEN=x" > "$X/$f"
done
assert_eq "$(export_project_files "$X" 0 | tr '\n' ' ')" "allowed_hosts home/.gitconfig.identity " \
  "a default export carries no secret and no copy of one"
assert_eq "$(export_project_files "$X" 1 | tr '\n' ' ')" \
  ".env.swp allowed_hosts env env.bak env~ home/.git-credentials home/.git-credentials~ home/.gitconfig.credentials.orig home/.gitconfig.identity home/.ssh/id_ed25519 " \
  "--with-home carries them, but never .env.sh (regenerated) or *.imported (this machine's review copy)"
path_in_list env.imported "$EXPORT_SKIP_PATHS" || fail "an archive's *.imported is ignored on import (EXP-04)"
# The patterns are matched, never expanded against the current directory, and
# filename expansion is back on afterwards.
( cd "$X" && path_in_list env.other "$EXPORT_SECRET_PATHS" ) || fail "env.* expanded against the cwd"
case $- in *f*) fail "path_in_list left filename expansion off";; esac

echo "ok"
